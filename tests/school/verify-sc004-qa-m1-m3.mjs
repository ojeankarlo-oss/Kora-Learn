// Static freeze/security-boundary checks only; no SQL, Docker or runtime execution.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import {execFileSync} from 'node:child_process';
const base='508b00e19326f176d3c92df5d6341fdafd27fb2d';
const git=(...args)=>execFileSync('git',args,{encoding:'utf8'});
const read=p=>fs.readFileSync(p,'utf8').replaceAll('\r\n','\n');
const original=p=>git('show',base+':'+p).replaceAll('\r\n','\n');
const sqlPath='tests/school/sql/sc004_trigger_acl_qa.sql';
const sql=read(sqlPath), before=original(sqlPath);
// Rebaseline 2026-12-18 (docs/audits/SC004-R58-QA-M1-M3.md): the former blanket
// freeze of migrations, inventory and workflows against base is replaced by exact,
// reviewed deltas. A/B and C/D stay byte-identical to base.
assert.equal(git('diff','--name-only',base,'--',
  'tests/school/sql/sc004_ab_qa.sql','tests/school/sql/sc004_cd_mutation_qa.sql').trim(),'');
// Migrations 001-051 unchanged; the only deltas since base are the new 052, the
// new 053 (PR-PILOT-01, SC-005) and the new 054 (PKG-1, SC-008 responsáveis).
const acl052='052_kora_platform_least_privilege_table_acl.sql';
const sc005='053_kora_school_sc005_academic_year_classes.sql';
const sc008='054_kora_school_sc008_guardians.sql';
// PKG-2: the new 055 (SC-009 matrículas).
const sc009='055_kora_school_sc009_enrollment.sql';
// PKG-3: the new 056 (SC-012 notas, médias e boletim).
const sc012='056_kora_school_sc012_grades_report_card.sql';
assert.equal(git('diff','--name-status',base,'--','supabase/migrations').trim(),
  'A\tsupabase/migrations/'+acl052+'\nA\tsupabase/migrations/'+sc005+'\nA\tsupabase/migrations/'+sc008+'\nA\tsupabase/migrations/'+sc009+'\nA\tsupabase/migrations/'+sc012);
const inventoryPath='tests/school/sc004-r58-migrations.txt';
assert.equal(read(inventoryPath),original(inventoryPath)+acl052+'\n'+sc005+'\n'+sc008+'\n'+sc009+'\n'+sc012+'\n');
// Relative to PR #10, only the backup addition and the two reviewed
// Payments steps checked below are allowed.
const workflowBase='95c3d8f932a72131a6ad52f4f08e5d229a708a7b';
const wfPath='.github/workflows/kora-payments-ci.yml';
assert.equal(git('diff','--no-renames','--name-status',workflowBase,'--','.github/workflows').trim(),
  'A\t.github/workflows/backup-r2.yml\nM\t'+wfPath, 'unexpected workflow delta');
const cutStep=(src,name)=>{
  const start=src.indexOf('      - name: '+name+'\n');
  assert(start>=0 && src.indexOf('      - name: '+name+'\n',start+1)<0,'workflow step '+name);
  const end=src.indexOf('\n      - name: ',start+1);
  assert(end>start,'workflow step end '+name);
  return [src.slice(0,start)+src.slice(end+1),src.slice(start,end+1)];
};
const wf=read(wfPath);
const [wfWithoutAcl,aclStep]=cutStep(wf,'Prove least-privilege table ACL (migration 052, R54 61/62)');
const [wfWithoutStatic,staticStep]=cutStep(wfWithoutAcl,'Run static SC-004 and ACL 052 verifiers');
// Issue #13 (stacked on PR #10): one reviewed UI assignment flow step.
const [wfWithoutUi,uiStep]=cutStep(wfWithoutStatic,'Run SC-004 UI assignment flow tests (Issue 13)');
// Issue #15: one reviewed PostgREST embed gate step (real FK catalog + counterproof).
const [wfWithoutEmbed,embedStep]=cutStep(wfWithoutUi,'Check PostgREST embeds against the migrated FK catalog (Issue 15)');
// PILOT-READINESS-01: one reviewed SC-011 question/assessment flow step.
const [wfWithoutSc011,sc011Step]=cutStep(wfWithoutEmbed,'Run SC-011 teacher question and assessment flow tests (PILOT-READINESS-01)');
// PR-PILOT-01: one reviewed SC-005 school year / class creation step.
const [wfWithoutSc005,sc005Step]=cutStep(wfWithoutSc011,'Run SC-005 academic year and class creation tests (PR-PILOT-01)');
// PKG-1: one reviewed SC-008 responsáveis / guardian link step.
const [wfWithoutSc008,sc008Step]=cutStep(wfWithoutSc005,'Run SC-008 responsáveis and guardian link tests (PKG-1)');
// PKG-2: one reviewed SC-009 enrollment / concurrency step.
const [wfWithoutSc009,sc009Step]=cutStep(wfWithoutSc008,'Run SC-009 student registration, enrollment and concurrency tests (PKG-2)');
// PKG-3: one reviewed SC-012 grades / report card step.
const [wfRest,sc012Step]=cutStep(wfWithoutSc009,'Run SC-012 grades and report card tests (PKG-3)');
assert.equal(wfRest,git('show',workflowBase+':'+wfPath).replaceAll('\r\n','\n'));
assert(wf.indexOf(aclStep)<wf.indexOf('      - name: Validate and replay canonical migrations\n'));
for(const token of ['CREATE DATABASE $db TEMPLATE kora_ci','tests/security/sql/acl052_snapshot.sql',
  'tests/security/sql/acl052_qa.sql','tests/security/sql/acl052_failclosed_selftest.sql',
  "KORA 052 P1 FAIL: least-privilege table ACL still open: ","qa_acl052_p1_holder:titulos:TRUNCATE",
  'ACL052_FAIL_CLOSED_ROLLBACK_CLEAN','ACL052_CLEANUP: FAIL'])assert(aclStep.includes(token),token);
assert.equal(aclStep.split('-f supabase/migrations/'+acl052).length,3,'052 must be applied twice (idempotency)');
assert(wf.indexOf(uiStep)>wf.indexOf('      - name: Validate and replay canonical migrations\n'));
assert.equal(uiStep,'      - name: Run SC-004 UI assignment flow tests (Issue 13)\n        run: |\n          set -euo pipefail\n'
  +'          psql -v ON_ERROR_STOP=1 -f tests/school/sql/sc004_ui_assignment_flow_qa.sql\n'
  +'          node --test tests/school/sc004-ui-atribuicoes.test.mjs\n\n');
assert(wf.indexOf(embedStep)>wf.indexOf('      - name: Validate and replay canonical migrations\n'));
assert.equal(embedStep,'      - name: Check PostgREST embeds against the migrated FK catalog (Issue 15)\n        run: |\n'
  +'          set -euo pipefail\n'
  +"          psql -v ON_ERROR_STOP=1 -At -F'|' -f tests/school/sql/postgrest_fk_catalog.sql > \"$RUNNER_TEMP/postgrest-fks.txt\"\n"
  +'          node --test tests/school/postgrest-embeds.test.mjs\n'
  +'          node scripts/check-postgrest-embeds.mjs --fks "$RUNNER_TEMP/postgrest-fks.txt" src\n'
  +"          sed 's/!turmas_curso_tenant_fk_sc003//' src/lib/api.js > \"$RUNNER_TEMP/api-embed-mutant.js\"\n"
  +'          if node scripts/check-postgrest-embeds.mjs --fks "$RUNNER_TEMP/postgrest-fks.txt" "$RUNNER_TEMP/api-embed-mutant.js"; then\n'
  +"            echo 'POSTGREST_EMBED_COUNTERPROOF: FAIL'\n"
  +'            exit 1\n          fi\n'
  +"          echo 'POSTGREST_EMBED_COUNTERPROOF: PASS'\n\n");
assert(wf.indexOf(sc011Step)>wf.indexOf('      - name: Validate and replay canonical migrations\n'));
assert.equal(sc011Step,'      - name: Run SC-011 teacher question and assessment flow tests (PILOT-READINESS-01)\n        run: |\n          set -euo pipefail\n'
  +'          psql -v ON_ERROR_STOP=1 -f tests/school/sql/sc011_teacher_question_qa.sql\n'
  +'          node --test tests/school/sc011-questoes.test.mjs\n\n');
assert(wf.indexOf(sc005Step)>wf.indexOf('      - name: Validate and replay canonical migrations\n'));
assert.equal(sc005Step,'      - name: Run SC-005 academic year and class creation tests (PR-PILOT-01)\n        run: |\n          set -euo pipefail\n'
  +'          psql -v ON_ERROR_STOP=1 -f tests/school/sql/sc005_pr_pilot_01_qa.sql\n'
  +'          node --test tests/school/sc005-ano-letivo.test.mjs\n\n');
assert(wf.indexOf(sc008Step)>wf.indexOf(sc005Step));
assert.equal(sc008Step,'      - name: Run SC-008 responsáveis and guardian link tests (PKG-1)\n        run: |\n          set -euo pipefail\n'
  +'          psql -v ON_ERROR_STOP=1 -f tests/school/sql/sc008_responsaveis_qa.sql\n'
  +'          node --test tests/school/sc008-responsaveis.test.mjs\n\n');
assert(wf.indexOf(sc009Step)>wf.indexOf(sc008Step));
assert.equal(sc009Step,'      - name: Run SC-009 student registration, enrollment and concurrency tests (PKG-2)\n        run: |\n          set -euo pipefail\n'
  +'          psql -v ON_ERROR_STOP=1 -f tests/school/sql/sc009_matriculas_qa.sql\n'
  +'          bash tests/school/sc009-concorrencia.sh\n'
  +'          node --test tests/school/sc009-matriculas.test.mjs\n\n');
assert(wf.indexOf(sc012Step)>wf.indexOf(sc009Step));
assert.equal(sc012Step,'      - name: Run SC-012 grades and report card tests (PKG-3)\n        run: |\n          set -euo pipefail\n'
  +'          psql -v ON_ERROR_STOP=1 -f tests/school/sql/sc012_notas_boletim_qa.sql\n'
  +'          node --test tests/school/sc012-notas.test.mjs\n\n');
for(const step of [aclStep,staticStep,uiStep,embedStep,sc011Step,sc005Step,sc008Step,sc009Step,sc012Step]){
  assert(!/\|\|\s*(true|:)\b|continue-on-error|exit 0/.test(step),'052 steps must not swallow failures');
}
assert(/^          set -euo pipefail$/m.test(aclStep));
for(const line of ['psql -v ON_ERROR_STOP=1 -f tests/security/sql/acl052_snapshot.sql',
  'psql -v ON_ERROR_STOP=1 -f tests/security/sql/acl052_qa.sql',
  'failclosed=$(psql -v ON_ERROR_STOP=1 -f tests/security/sql/acl052_failclosed_selftest.sql 2>&1)'])
  assert(aclStep.split('\n').some(l=>l.trim()===line),line);
assert.equal(staticStep.split('\n').filter(l=>l.trim().startsWith('node ')).length,4);
for(const v of ['verify-sc004-r58.mjs','verify-sc004-auth-acl.mjs','verify-sc004-qa-m1-m3.mjs'])
  assert(staticStep.includes('node tests/school/'+v),v);
assert(staticStep.includes('node tests/security/verify-acl052.mjs'));
// The runner freeze admits only the reviewed socket-to-loopback readiness delta
// and the canonical inventory count: 50 -> 51 with 052, 51 -> 52 with 053 (PR-PILOT-01),
// 52 -> 53 with 054 (PKG-1, SC-008), 53 -> 54 with 055 (PKG-2, SC-009), 54 -> 55 with 056 (PKG-3, SC-012).
const runnerPath='tests/school/run-sc004-r58.sh';
const oldReady='pg_isready -U supabase_admin -d kora_ci';
const tcpReady='pg_isready -h 127.0.0.1 -p 5432 -U supabase_admin -d kora_ci';
const oldCount="[[ ${#migrations[@]} == 50 && ${#expected_migrations[@]} == 50 ]] || {\n  echo 'BLOCKED: expected 49 historical migrations plus SC004 ACL migration 051' >&2; exit 2;";
const newCount="[[ ${#migrations[@]} == 55 && ${#expected_migrations[@]} == 55 ]] || {\n  echo 'BLOCKED: expected 54 historical migrations plus SC-012 migration 056' >&2; exit 2;";
assert.equal(original(runnerPath).split(oldReady).length,2);
assert.equal(original(runnerPath).split(oldCount).length,2);
assert.equal(read(runnerPath),original(runnerPath).replace(oldReady,tcpReady).replace(oldCount,newCount));
const cd=read('tests/school/sql/sc004_cd_mutation_qa.sql');
assert.equal(cd,original('tests/school/sql/sc004_cd_mutation_qa.sql'));
assert.equal([...cd.matchAll(/insert into qa_mutation_results values \('(M\d+)','KILLED'/g)].length,22);
assert(cd.includes("qa_expect_result('M20-INVALID','INVALID')"));
assert(!sql.includes('insert into qa_mutation_results'));
const bindingStart=sql.indexOf('DO $binding$');
const bindingEnd=sql.indexOf('$binding$;',bindingStart);
assert(bindingStart>=0 && bindingEnd>bindingStart,'binding block must exist');
const binding=sql.slice(bindingStart,bindingEnd);
assert(binding.includes('EXECUTE FUNCTION public.%I()'));
assert(binding.includes("failure_state='42501' AND failure_message='permission denied for function public.'||function_name"));
assert(!/\b(?:LIKE|ILIKE|strpos)\b/i.test(binding),'binding must retain exact error comparison');
const gate=source=>source.slice(source.indexOf('DO $gate$'));
assert.equal(gate(sql),gate(before).replace('<>10','<>13'));
// Two retained named-grant rows + one MEMBER reachability row; mutated FAIL
// rolls back and the NOINHERIT self-test is archived outside qa_results.
const named=sql.slice(sql.indexOf('-- R58 named-grant mutation'),sql.indexOf('-- Controlled fixture'));
assert.equal((named.match(/GRANT EXECUTE ON FUNCTION/g)||[]).length,1);
assert(named.includes('GRANT EXECUTE ON FUNCTION public.sc004_assignment_lifecycle() TO service_role;'));
assert(named.includes("expected='DENY' AND observed='DENY' AND result='PASS'"));
assert(named.includes("expected='DENY' AND observed='ALLOW' AND result='FAIL'"));
assert(named.includes("has_function_privilege('public','public.sc004_assignment_lifecycle()','EXECUTE') IS DISTINCT FROM false"));
assert(named.indexOf("SELECT * FROM qa_results WHERE id='R58-ACL-NAMED-GRANT-MUTATED'")<named.indexOf('ROLLBACK;'));
assert(named.indexOf('ROLLBACK;')<named.indexOf("qa_probe_l4_execute('R58-ACL-NAMED-GRANT-ROLLBACK')"));
assert(named.includes("EXISTS (SELECT 1 FROM qa_results WHERE id='R58-ACL-NAMED-GRANT-MUTATED')"));
assert(sql.includes("pg_has_role(actor.oid,reachable.oid,'MEMBER')"));
assert(sql.includes("pg_has_role(actor.oid,reachable.oid,'USAGE') AS immediately_inherited"));
assert(sql.includes("has_function_privilege(reachable.oid,f.signature,'EXECUTE')"));
const fixture=sql.slice(sql.indexOf('DO $noinherit$'),sql.indexOf('DROP TABLE qa_sc004_acl_probe.target;'));
assert(fixture.includes('CREATE ROLE sc004_r58_qa_noinherit NOLOGIN NOINHERIT;'));
assert(fixture.includes('GRANT sc004_r58_qa_executor TO sc004_r58_qa_noinherit;'));
assert(fixture.includes("pg_has_role('sc004_r58_qa_noinherit','sc004_r58_qa_executor','MEMBER')"));
assert(fixture.includes("NOT pg_has_role('sc004_r58_qa_noinherit','sc004_r58_qa_executor','USAGE')"));
assert(fixture.includes("NOT has_function_privilege('sc004_r58_qa_noinherit'"));
assert(fixture.includes("qa_archive_selftest('R58-ACL-NOINHERIT-SELFTEST','SET_ROLE_ONLY')"));
assert(!/ALTER\s+(?:ROLE|FUNCTION)|TO\s+(?:postgres|anon|authenticated|service_role)\b/i.test(fixture));
const setup=read('tests/school/configure-sc004-scram.sh');
for(const line of ["qa_negative_auth AUTH_NO_PASSWORD '' 'no password supplied'",
  "qa_negative_auth AUTH_WRONG_PASSWORD 'sc004-negative-not-a-real-secret' 'password authentication failed'"]) {
  assert(original('tests/school/configure-sc004-scram.sh').includes(line));assert(setup.includes(line));
}
assert(!/^sleep 1$/m.test(setup));
assert(setup.includes('qa_limit=10'));
assert(setup.includes('qa_attempt<=qa_limit'));
assert(setup.includes('"$qa_mode" == AUTH_NO_PASSWORD && "$qa_code" == 0'));
assert(setup.includes('"$qa_attempt" -lt "$qa_limit"'));
assert(setup.includes('PGCONNECT_TIMEOUT=5'));
assert(!/(?:printf|echo)[^\n]*\$qa_output/.test(setup));
assert(setup.includes('raw diagnostic suppressed'));
console.log(JSON.stringify({result:'STATIC PASS',base,m1:'PASS/DENY -> FAIL/ALLOW -> PASS/DENY assertions prepared',
  m2:'MEMBER vs USAGE and rolled-back QA-only NOINHERIT fixture',m3:'maximum 10 passwordless probes; only pre-reload success is retried',
  retainedR58NormalRows:13,frozenCDMutationGroups:22,m20:'INVALID',runtime:'NOT RUN',blocker1:'FIXED (static); runtime NOT RUN',
  rebaseline:{migrations:'001-051 unchanged; +'+acl052+' +'+sc005+' +'+sc008+' +'+sc009+' +'+sc012,workflowBase,runnerDeltas:['loopback readiness','50->55 inventory']}},null,2));
