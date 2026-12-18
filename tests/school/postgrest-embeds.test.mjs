// Issue #15 — testes do verificador de embeds PostgREST ambíguos.
// Catálogo sintético mínimo; o CI roda o verificador com o catálogo REAL do banco migrado.
import { test } from "node:test";
import assert from "node:assert/strict";
import { parseFks, buildIndex, checkSource, checkSelect } from "../../scripts/check-postgrest-embeds.mjs";

const index = buildIndex(parseFks(`
turmas|cursos|turmas_curso_id_fkey
turmas|cursos|turmas_curso_tenant_fk_sc003
disciplinas|cursos|disciplinas_curso_id_fkey
disciplinas|cursos|disciplinas_curso_tenant_fk_sc003
presencas|registros_aula|presencas_registro_aula_id_fkey
presencas|registros_aula|presencas_registro_tenant_fk_sc003
atribuicoes_academicas_professor|usuarios|atribuicoes_academicas_professor_professor_id_fkey
atribuicoes_academicas_professor|turmas|atribuicoes_academicas_professor_turma_id_fkey
`));
const run = (src) => checkSource(src, index, "x.js");

test("embed muitos-para-um ambíguo é acusado", () => {
  const { findings } = run(`supabase.from("turmas").select("id, curso:cursos(id, nome)")`);
  assert.equal(findings.length, 1);
  assert.match(findings[0], /turmas -> curso:cursos: ambíguo \(2 FKs: turmas_curso_id_fkey, turmas_curso_tenant_fk_sc003\)/);
});

test("embed um-para-muitos (direção reversa) ambíguo é acusado", () => {
  const { findings } = run(`supabase.from("registros_aula").select("id, presencas(situacao)")`);
  assert.equal(findings.length, 1);
  assert.match(findings[0], /registros_aula -> presencas: ambíguo/);
});

test("embed aninhado: cada nível é verificado", () => {
  const { findings } = run(`supabase.from("turmas").select("id, curso:cursos!turmas_curso_tenant_fk_sc003(id, disciplinas(id))")`);
  assert.deepEqual(findings.map((f) => f.replace(/^x\.js:\d+: /, "")), [
    "cursos -> disciplinas: ambíguo (2 FKs: disciplinas_curso_id_fkey, disciplinas_curso_tenant_fk_sc003); use !<fk>",
  ]);
});

test("hint válido em todos os níveis passa", () => {
  const { findings } = run(`supabase
    .from("turmas")
    .select("id, nome, curso:cursos!turmas_curso_tenant_fk_sc003(id, nome, disciplinas!disciplinas_curso_tenant_fk_sc003(id, nome, ordem))")`);
  assert.deepEqual(findings, []);
});

test("template string em várias linhas com espaços antes do parêntese", () => {
  const src = "supabase.from(\"registros_aula\").select(`\n  id,\n  presencas ( situacao )\n`)";
  assert.equal(run(src).findings.length, 1);
  const ok = "supabase.from(\"registros_aula\").select(`\n  id,\n  presencas!presencas_registro_tenant_fk_sc003 ( situacao )\n`)";
  assert.deepEqual(run(ok).findings, []);
});

test("hint que não é FK entre as duas tabelas é acusado", () => {
  const a = run(`supabase.from("turmas").select("curso:cursos!disciplinas_curso_tenant_fk_sc003(id)")`).findings;
  assert.match(a[0], /hint !disciplinas_curso_tenant_fk_sc003 não é FK entre turmas e cursos/);
  const b = run(`supabase.from("turmas").select("curso:cursos!fk_inexistente(id)")`).findings;
  assert.match(b[0], /hint !fk_inexistente não é FK/);
});

test("!inner/!left não contam como desambiguação; dois hints são acusados", () => {
  assert.match(run(`supabase.from("turmas").select("curso:cursos!inner(id)")`).findings[0], /ambíguo/);
  assert.deepEqual(run(`supabase.from("turmas").select("curso:cursos!turmas_curso_tenant_fk_sc003!inner(id)")`).findings, []);
  assert.match(run(`supabase.from("turmas").select("curso:cursos!turmas_curso_id_fkey!turmas_curso_tenant_fk_sc003(id)")`).findings[0], /mais de um hint/);
});

test("par com FK única não é acusado (regra não é ampla demais)", () => {
  const { findings } = run(`supabase.from("atribuicoes_academicas_professor").select("id, professor:usuarios(id, nome), turma:turmas(id, nome)")`);
  assert.deepEqual(findings, []);
});

test("select não literal é listado como não analisado, não como aprovado nem reprovado", () => {
  const r = run(`supabase.from("questoes").select(campos).eq("ativa", true)`);
  assert.deepEqual(r.findings, []);
  assert.equal(r.unanalyzed.length, 1);
  const t = run("supabase.from(\"turmas\").select(`id, ${extra}`)");
  assert.equal(t.unanalyzed.length, 1);
});

test("colunas simples e aspas simples", () => {
  assert.deepEqual(run(`supabase.from('turmas').select('id, nome, curso_id')`).findings, []);
  assert.equal(run(`supabase.from('turmas').select('curso:cursos(id)')`).findings.length, 1);
});

test("catálogo vazio ou malformado falha fechado", () => {
  assert.throws(() => parseFks(""), /catálogo de FKs vazio/);
  assert.throws(() => parseFks("turmas|cursos"), /linha de FK inválida/);
});

test("checkSelect isolado: tabela sem FKs conhecidas não é acusada", () => {
  assert.deepEqual(checkSelect("leads", "id, nome", index, "y"), []);
});
