// PKG-2 — SC-009 (cadastro de estudantes e matrícula oficial) pela API REAL do stack
// descartável (GoTrue + PostgREST + Postgres). Cada chamada é a de src/lib/apiMatriculas.js.
// Negações exigem SQLSTATE e mensagem exatos. Executa UMA vez por stack (ano "PKG-2 API 2038").
// Deixa a turma "PKG-2 Turma UI" (1 vaga, vazia) para a jornada de interface.
import { test } from "node:test";
import assert from "node:assert/strict";
import { M, as, anon, ids, signUp, RUN_ID, saveState } from "../lib/harness.mjs";

const GESTAO = "gestao ativa da escola requerida";
const A = { curso: ids.curso("A"), unidade: M.unidades.A.id };
const st = {};

function denied(res, code, message, label) {
  assert.ok(res.error, `${label}: esperado erro ${code}, obtido sucesso (${JSON.stringify(res.data)?.slice(0, 200)})`);
  assert.equal(res.error.code, code, `${label}: SQLSTATE ${res.error.code} (${res.error.message})`);
  assert.equal(res.error.message, message, `${label}: mensagem inesperada`);
}
function okData(res, label) {
  if (res.error) throw new Error(`${label}: ${res.error.code} ${res.error.message}`);
  return res.data;
}
// apiMatriculas.js
const cadastrar = (c, nome, email, cpf = null) => c.rpc("cadastrar_estudante", { p_nome: nome, p_email: email, p_cpf: cpf, p_telefone: null, p_unidade_id: A.unidade });
const matricular = (c, aluno, turma) => c.rpc("matricular_estudante", { p_aluno_id: aluno, p_turma_id: turma });
const ativasDoAno = (c, ano) => c.from("matriculas")
  .select("id, turma_id, data_matricula, aluno:usuarios!matriculas_usuario_tenant_fk_sc003(id, nome, email, auth_user_id)")
  .eq("ano_letivo_id", ano).eq("situacao", "ativa").order("data_matricula", { ascending: false });

test("K1 gestor A prepara ano e turmas (SC-005) e cadastra estudantes (SC-009)", async () => {
  const g = await as("gestorA");
  st.ano = okData(await g.rpc("criar_ano_letivo", { p_nome: "PKG-2 API 2038", p_data_inicio: "2038-02-01", p_data_fim: "2038-12-15", p_regime: "bimestral", p_oferta: "regular" }), "ano");
  const turma = (nome, vagas) => g.rpc("criar_turma", { p_ano_letivo_id: st.ano, p_curso_id: A.curso, p_unidade_id: A.unidade, p_nome: nome, p_max_alunos: vagas, p_data_inicio: null, p_data_fim: null });
  st.t2 = okData(await turma("PKG-2 Turma API", 2), "turma 2 vagas");
  st.tOutra = okData(await turma("PKG-2 Turma API B", null), "turma sem limite");
  st.tUi = okData(await turma("PKG-2 Turma UI", 1), "turma da UI");
  saveState("sc009", { ano: st.ano, tUi: st.tUi, t2: st.t2 });
  st.e = [];
  for (const n of [1, 2, 3]) {
    const r = okData(await cadastrar(g, `PKG-2 Estudante ${n}`, `pkg2-est${n}-${RUN_ID}@kora-staging.invalid`), `cadastro ${n}`);
    assert.match(r.convite, /^[0-9a-f]{64}$/);
    st.e.push(r);
  }
  denied(await cadastrar(g, "Dup", `PKG2-EST1-${RUN_ID}@kora-staging.invalid`), "23505", "ja existe usuario com este email nesta escola", "e-mail duplicado");
});

test("K2 matrícula oficial ativa com escola, curso, turma, unidade e ano derivados", async () => {
  const g = await as("gestorA");
  const id = okData(await matricular(g, st.e[0].aluno_id, st.t2), "matrícula 1");
  const row = okData(await g.from("matriculas").select("id, tenant_id, curso_id, turma_id, unidade_id, ano_letivo_id, situacao, origem").eq("id", id), "linha");
  assert.deepEqual(row, [{ id, tenant_id: ids.tenant("A"), curso_id: A.curso, turma_id: st.t2, unidade_id: A.unidade, ano_letivo_id: st.ano, situacao: "ativa", origem: "manual" }]);
  const lista = okData(await ativasDoAno(g, st.ano), "lista pelo embed da tela");
  assert.deepEqual(lista.map((m) => m.aluno?.nome), ["PKG-2 Estudante 1"]);
});

test("K3 duplicidade e capacidade", async () => {
  const g = await as("gestorA");
  denied(await matricular(g, st.e[0].aluno_id, st.t2), "23505", "estudante ja possui matricula nesta turma", "mesma turma");
  denied(await matricular(g, st.e[0].aluno_id, st.tOutra), "23505", "estudante ja possui matricula ativa neste curso e ano letivo", "mesmo curso e ano");
  okData(await matricular(g, st.e[1].aluno_id, st.t2), "segunda vaga");
  denied(await matricular(g, st.e[2].aluno_id, st.t2), "23514", "turma sem vagas disponiveis", "turma lotada");
  const ins = await g.from("matriculas").insert({ tenant_id: ids.tenant("A"), usuario_id: st.e[2].aluno_id, curso_id: A.curso, turma_id: st.t2, unidade_id: A.unidade }).select("id");
  denied(ins, "23514", "turma sem vagas disponiveis", "insert direto em turma lotada");
  const ocupadas = okData(await ativasDoAno(g, st.ano), "ocupação").filter((m) => m.turma_id === st.t2).length;
  assert.equal(ocupadas, 2);
});

test("K4 isolamento entre escolas e autorização", async () => {
  const gb = await as("gestorB");
  denied(await matricular(gb, st.e[2].aluno_id, st.tOutra), "23514", "estudante nao encontrado ou inativo nesta escola", "B matricula aluno da A");
  denied(await matricular(gb, ids.user("alunoB1"), st.tOutra), "23514", "turma nao encontrada nesta escola", "B usa turma da A");
  assert.deepEqual(okData(await ativasDoAno(gb, st.ano), "B lê matrículas da A"), []);
  denied(await matricular(await as("profA1"), st.e[2].aluno_id, st.tOutra), "42501", GESTAO, "professor matricula");
  denied(await cadastrar(await as("profA1"), "Prof", `prof-cad-${RUN_ID}@kora-staging.invalid`), "42501", GESTAO, "professor cadastra");
  denied(await matricular(await as("alunoA1"), ids.user("alunoA1"), st.tOutra), "42501", GESTAO, "aluno se matricula");
  denied(await matricular(anon(), st.e[2].aluno_id, st.tOutra), "42501", "permission denied for function matricular_estudante", "anon matricula");
  denied(await cadastrar(anon(), "Anon", `anon-${RUN_ID}@kora-staging.invalid`), "42501", "permission denied for function cadastrar_estudante", "anon cadastra");
});

test("K5 primeiro acesso pelo convite: o estudante vê a própria matrícula", async () => {
  const est = await signUp(`pkg2-est1-${RUN_ID}@kora-staging.invalid`);
  assert.equal(okData(await est.client.rpc("vincular_minha_conta", { p_convite: st.e[0].convite }), "vincular"), true);
  const minhas = okData(await est.client.from("matriculas").select("turma_id, situacao, ano_letivo_id"), "minhas matrículas");
  assert.deepEqual(minhas, [{ turma_id: st.t2, situacao: "ativa", ano_letivo_id: st.ano }]);
  denied(await est.client.rpc("vincular_minha_conta", { p_convite: st.e[0].convite }), "42501", "identidade nao elegivel", "convite reutilizado");
});

test("K6 legado preservado: matrículas da carga inicial seguem sem ano letivo", async () => {
  const g = await as("gestorA");
  const legado = okData(await g.from("matriculas").select("id, ano_letivo_id, situacao").eq("id", M.matriculas.alunoA1.id), "legado");
  assert.deepEqual(legado, [{ id: M.matriculas.alunoA1.id, ano_letivo_id: null, situacao: legado[0]?.situacao }]);
  assert.equal(legado[0].ano_letivo_id, null);
});
