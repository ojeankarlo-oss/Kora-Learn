// PKG-2 — regras puras e contratos da matrícula oficial (SC-009). A autorização real
// é testada no PostgreSQL descartável (tests/school/sql/sc009_matriculas_qa.sql) e a
// concorrência em tests/school/sc009-concorrencia.sh.
import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import { ocupacaoPorTurma, vagasDaTurma, rotuloVagas, validarNovoEstudante, mensagemErroMatricula, MENSAGENS } from "../../src/lib/matriculas.js";

const migration = fs.readFileSync(new URL("../../supabase/migrations/055_kora_school_sc009_enrollment.sql", import.meta.url), "utf8");
const legado = ["039", "042"].map((n) => fs.readdirSync(new URL("../../supabase/migrations/", import.meta.url)).find((f) => f.startsWith(n)))
  .map((f) => fs.readFileSync(new URL(`../../supabase/migrations/${f}`, import.meta.url), "utf8")).join("\n");
const semComentarios = (s) => s.replace(/--[^\n]*/g, "");

test("ocupação e vagas por turma", () => {
  const oc = ocupacaoPorTurma([{ turma_id: "t1" }, { turma_id: "t1" }, { turma_id: "t2" }, { turma_id: null }]);
  assert.deepEqual(oc, { t1: 2, t2: 1 });
  assert.deepEqual(vagasDaTurma({ id: "t1", max_alunos: 2 }, oc), { ocupadas: 2, limite: 2, livres: 0, lotada: true });
  assert.deepEqual(vagasDaTurma({ id: "t2", max_alunos: 30 }, oc), { ocupadas: 1, limite: 30, livres: 29, lotada: false });
  assert.deepEqual(vagasDaTurma({ id: "t3", max_alunos: null }, oc), { ocupadas: 0, limite: null, livres: null, lotada: false });
  assert.equal(rotuloVagas(vagasDaTurma({ id: "t1", max_alunos: 2 }, oc)), "2/2 · lotada");
  assert.equal(rotuloVagas(vagasDaTurma({ id: "t2", max_alunos: 2 }, oc)), "1/2 · 1 vaga");
});

test("pré-validação do novo estudante (o banco valida de novo)", () => {
  assert.equal(validarNovoEstudante({ nome: "Ana", email: "ana@x.invalid", cpf: "111.444.777-35" }), null);
  assert.match(validarNovoEstudante({ nome: " ", email: "ana@x.invalid" }), /nome/);
  assert.match(validarNovoEstudante({ nome: "Ana", email: "ana" }), /e-mail/);
  assert.match(validarNovoEstudante({ nome: "Ana", email: "ana@x.invalid", cpf: "123" }), /CPF/);
});

test("toda mensagem mapeada existe literalmente nas migrations (contrato)", () => {
  for (const chave of Object.keys(MENSAGENS)) {
    assert.ok(migration.includes(`'${chave}'`) || legado.includes(`'${chave}'`), `mensagem ausente: ${chave}`);
  }
  assert.equal(mensagemErroMatricula({ code: "23514", message: "turma sem vagas disponiveis" }), "A turma não tem vagas disponíveis.");
  assert.equal(mensagemErroMatricula({ code: "42501", message: "permission denied for function matricular_estudante" }), "Sem permissão para esta operação.");
  assert.match(mensagemErroMatricula(new TypeError("Failed to fetch")), /conexão/);
});

test("API: matrícula envia só estudante e turma; escola/curso/ano vêm do banco", () => {
  const api = fs.readFileSync(new URL("../../src/lib/apiMatriculas.js", import.meta.url), "utf8");
  const i = api.indexOf("export async function matricularEstudante(");
  const corpo = api.slice(i, api.indexOf("\n}\n", i));
  assert.ok(corpo.includes('supabase.rpc("matricular_estudante"'));
  assert.ok(!/tenant|curso|ano_letivo|unidade/i.test(corpo), corpo);
  assert.ok(api.includes('supabase.rpc("cadastrar_estudante"'));
  assert.ok(!/from\("matriculas"\)\s*\.(insert|update|upsert)/.test(api), "nenhuma escrita direta em matriculas");
});

test("migration 055: trava da turma, RPCs INVOKER, índice de duplicidade e legado sem backfill", () => {
  const sql = semComentarios(migration);
  assert.ok(sql.includes("SELECT * INTO v_turma FROM public.turmas t WHERE t.id = NEW.turma_id FOR UPDATE;"), "trava da linha da turma");
  assert.ok(sql.includes("NEW.ano_letivo_id := v_turma.ano_letivo_id;"), "ano sempre derivado da turma");
  assert.ok(/CREATE UNIQUE INDEX matriculas_ativa_aluno_curso_ano_key_sc009\s+ON public\.matriculas\(tenant_id, usuario_id, curso_id, ano_letivo_id\)\s+WHERE situacao = 'ativa' AND ano_letivo_id IS NOT NULL;/.test(sql));
  for (const nome of ["cadastrar_estudante", "matricular_estudante"]) {
    const i = sql.indexOf(`CREATE OR REPLACE FUNCTION public.${nome}(`);
    const corpo = sql.slice(i, sql.indexOf("$$;", i));
    assert.ok(/SECURITY INVOKER/.test(corpo) && !/SECURITY DEFINER/.test(corpo), nome);
    assert.ok(corpo.indexOf("gestao ativa da escola requerida") < corpo.indexOf("current_tenant_id()"), `${nome}: autorização antes de qualquer consulta`);
  }
  assert.ok(!/UPDATE public\.matriculas SET ano_letivo_id/i.test(sql), "sem backfill");
  assert.ok(!/CREATE POLICY|DROP POLICY|GRANT (SELECT|INSERT|UPDATE|DELETE)/i.test(sql), "políticas e grants de tabela existentes intactos");
});
