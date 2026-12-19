// PR-PILOT-01 — SC-005 (ano e períodos letivos) + criação oficial de turmas pela API
// REAL do stack descartável (GoTrue signInWithPassword + PostgREST + Postgres local).
// Cada chamada é a mesma de src/lib/api.js (mesmas RPCs e selects/embeds).
// Negações exigem SQLSTATE e mensagem exatos: um erro não relacionado não prova o controle.
// Executa UMA vez por stack provisionado (ano "PR-PILOT-01 API 2031" na Escola A).
import { test } from "node:test";
import assert from "node:assert/strict";
import { M, as, anon, ids } from "../lib/harness.mjs";

const A = { tenant: ids.tenant("A"), curso: ids.curso("A"), unidade: M.unidades.A.id, mat: ids.disciplina("A"), turmaA1: ids.turma("A1") };
const B = { curso: ids.curso("B"), unidade: M.unidades.B.id };
const ANO = "PR-PILOT-01 API 2031";
const TURMA = "PR-PILOT-01 6º Ano API";
const GESTAO = "gestao ativa da escola requerida";

function denied(res, code, message, label) {
  assert.ok(res.error, `${label}: esperado erro ${code}, obtido sucesso (${JSON.stringify(res.data)?.slice(0, 200)})`);
  assert.equal(res.error.code, code, `${label}: SQLSTATE ${res.error.code} (${res.error.message})`);
  assert.equal(res.error.message, message, `${label}: mensagem inesperada`);
}
function okData(res, label) {
  assert.ifError(res.error ? new Error(`${label}: ${res.error.code} ${res.error.message}`) : null);
  return res.data;
}

// api.js (SC-005)
const listarAnos = (c) => c.from("anos_letivos").select("id, nome, data_inicio, data_fim, regime, situacao").order("data_inicio", { ascending: false });
const listarPeriodos = (c, ano) => c.from("periodos_letivos").select("id, ordem, nome, data_inicio, data_fim").eq("ano_letivo_id", ano).order("ordem");
const criarAno = (c, nome, ini, fim, regime) => c.rpc("criar_ano_letivo", { p_nome: nome, p_data_inicio: ini, p_data_fim: fim, p_regime: regime });
const criarPeriodo = (c, ano, ordem, nome, ini, fim) => c.rpc("criar_periodo_letivo", { p_ano_letivo_id: ano, p_ordem: ordem, p_nome: nome, p_data_inicio: ini, p_data_fim: fim });
const situacao = (c, ano, s) => c.rpc("alterar_situacao_ano_letivo", { p_ano_letivo_id: ano, p_situacao: s });
const listarTurmas = (c, ano) => c.from("turmas")
  .select("id, nome, ativa, max_alunos, data_inicio, data_fim, curso:cursos!turmas_curso_tenant_fk_sc003(id, nome), unidade:unidades!turmas_unidade_tenant_fk_sc003(id, nome)")
  .eq("ano_letivo_id", ano).order("nome");
const criarTurma = (c, ano, curso, unidade, nome) => c.rpc("criar_turma", {
  p_ano_letivo_id: ano, p_curso_id: curso, p_unidade_id: unidade, p_nome: nome, p_max_alunos: 30, p_data_inicio: null, p_data_fim: null });
const minhas = async (c) => (okData(await c.rpc("my_teacher_assignments"), "my_teacher_assignments") ?? []).map((r) => `${r.class_name}/${r.subject_name}`).sort();

const st = {};

test("J1 gestor A cria ano letivo e períodos ordenados (SC-005)", async () => {
  const g = await as("gestorA");
  st.ano = okData(await criarAno(g, ANO, "2031-02-01", "2031-12-15", "bimestral"), "criar_ano_letivo");
  assert.match(String(st.ano), /^[0-9a-f-]{36}$/);
  okData(await criarPeriodo(g, st.ano, 1, "1º bimestre", "2031-02-01", "2031-04-15"), "1º bimestre");
  okData(await criarPeriodo(g, st.ano, 2, "2º bimestre", "2031-04-16", "2031-06-30"), "2º bimestre");
  const anos = okData(await listarAnos(g), "listarAnosLetivos");
  const meu = anos.find((a) => a.id === st.ano);
  assert.deepEqual([meu?.nome, meu?.regime, meu?.situacao], [ANO, "bimestral", "planejamento"]);
  const ps = okData(await listarPeriodos(g, st.ano), "listarPeriodosLetivos");
  assert.deepEqual(ps.map((p) => `${p.ordem}:${p.nome}`), ["1:1º bimestre", "2:2º bimestre"]);
});

test("J2 datas inválidas e sobreposições são rejeitadas com a mensagem do controle", async () => {
  const g = await as("gestorA");
  denied(await criarPeriodo(g, st.ano, 3, "sobreposto", "2031-06-01", "2031-07-15"), "23514", "periodo sobreposto a outro periodo do mesmo ano letivo", "período sobreposto");
  denied(await criarPeriodo(g, st.ano, 3, "fora", "2031-12-01", "2032-01-10"), "23514", "periodo fora das datas do ano letivo", "período fora do ano");
  denied(await criarPeriodo(g, st.ano, 5, "5º", "2031-11-01", "2031-11-10"), "23514", "ordem do periodo excede o regime bimestral do ano letivo", "ordem além do regime");
  denied(await criarAno(g, "PR-PILOT-01 sobreposto", "2031-12-01", "2032-03-01", "semestral"), "23514", "ano letivo sobreposto a outro ano letivo desta escola", "ano sobreposto");
  denied(await criarAno(g, "PR-PILOT-01 invertido", "2033-12-01", "2033-02-01", "semestral"), "22023", "datas do ano letivo invalidas", "ano invertido");
});

test("J3 gestor A cria turma vinculada ao ano e a lista pelo embed da tela", async () => {
  const g = await as("gestorA");
  st.turma = okData(await criarTurma(g, st.ano, A.curso, A.unidade, `  ${TURMA} `), "criar_turma");
  const ts = okData(await listarTurmas(g, st.ano), "listarTurmasDoAnoLetivo");
  assert.equal(ts.length, 1);
  assert.deepEqual([ts[0].id, ts[0].nome, ts[0].ativa, ts[0].max_alunos, ts[0].data_inicio, ts[0].data_fim, ts[0].curso?.nome, ts[0].unidade?.nome],
    [st.turma, TURMA, true, 30, "2031-02-01", "2031-12-15", M.cursos.A.nome, M.unidades.A.nome]);
  denied(await criarTurma(g, st.ano, A.curso, A.unidade, TURMA.toLowerCase()), "23505", "ja existe turma com este nome neste ano letivo, curso e unidade", "turma duplicada");
  denied(await criarTurma(g, st.ano, B.curso, A.unidade, "Curso de B"), "23514", "curso nao encontrado ou inativo nesta escola", "curso de outra escola");
});

test("J4 gestor B não lê nem usa dados da Escola A", async () => {
  const gb = await as("gestorB");
  const anos = okData(await listarAnos(gb), "anos B");
  assert.ok(!anos.some((a) => a.id === st.ano), "gestor B viu o ano da Escola A");
  assert.deepEqual(okData(await listarPeriodos(gb, st.ano), "períodos A por B"), []);
  assert.deepEqual(okData(await listarTurmas(gb, st.ano), "turmas A por B"), []);
  denied(await criarTurma(gb, st.ano, B.curso, B.unidade, "Intrusa"), "23514", "ano letivo nao encontrado nesta escola", "B cria turma no ano de A");
  denied(await criarPeriodo(gb, st.ano, 3, "intruso", "2031-07-01", "2031-07-20"), "23514", "ano letivo nao encontrado nesta escola", "B cria período no ano de A");
  denied(await situacao(gb, st.ano, "encerrado"), "23514", "ano letivo nao encontrado nesta escola", "B encerra ano de A");
  const upd = await gb.from("anos_letivos").update({ situacao: "encerrado" }).eq("id", st.ano).select("id");
  assert.deepEqual(okData(upd, "update direto por B"), [], "update de B afetou o ano de A");
});

test("J5 professor não cria turma; aluno e anon não criam nem alteram períodos", async () => {
  const p = await as("profA1");
  denied(await criarTurma(p, st.ano, A.curso, A.unidade, "Do professor"), "42501", GESTAO, "professor cria turma");
  denied(await criarAno(p, "Do professor", "2035-02-01", "2035-12-01", "bimestral"), "42501", GESTAO, "professor cria ano");
  assert.deepEqual(okData(await listarAnos(p), "anos por professor"), []);
  const al = await as("alunoA1");
  denied(await criarPeriodo(al, st.ano, 3, "aluno", "2031-08-01", "2031-09-30"), "42501", GESTAO, "aluno cria período");
  denied(await situacao(al, st.ano, "encerrado"), "42501", GESTAO, "aluno altera situação");
  assert.deepEqual(okData(await listarAnos(al), "anos por aluno"), []);
  const an = anon();
  denied(await criarPeriodo(an, st.ano, 3, "anon", "2031-08-01", "2031-09-30"), "42501", "permission denied for function criar_periodo_letivo", "anon cria período");
  denied(await criarTurma(an, st.ano, A.curso, A.unidade, "Anon"), "42501", "permission denied for function criar_turma", "anon cria turma");
  denied(await listarAnos(an), "42501", "permission denied for table anos_letivos", "anon lê anos");
});

test("J6 turma criada não concede acesso; só a atribuição canônica (SC-004) concede", async () => {
  const g = await as("gestorA");
  const p2 = await as("profA2");
  const antes = await minhas(p2);
  assert.ok(!antes.some((x) => x.startsWith(`${TURMA}/`)), "profA2 recebeu a turma nova sem atribuição");
  const atrib = okData(await g.rpc("create_teacher_assignment", { p_teacher_user_id: ids.user("profA2"), p_class_id: st.turma, p_subject_id: A.mat }), "create_teacher_assignment");
  assert.ok((await minhas(p2)).includes(`${TURMA}/${M.disciplinas.A.nome}`), "atribuição canônica não deu acesso");
  assert.equal(okData(await g.rpc("revoke_teacher_assignment", { p_assignment_id: atrib }), "revoke"), true);
  assert.deepEqual(await minhas(p2), antes, "revogação não restaurou o estado anterior");
});

test("J7 encerrar preserva histórico e congela o ano; turma legada intacta", async () => {
  const g = await as("gestorA");
  assert.equal(okData(await situacao(g, st.ano, "em_andamento"), "iniciar"), true);
  assert.equal(okData(await situacao(g, st.ano, "encerrado"), "encerrar"), true);
  denied(await situacao(g, st.ano, "em_andamento"), "23514", "ano letivo encerrado nao pode ser alterado", "reabrir");
  denied(await criarTurma(g, st.ano, A.curso, A.unidade, "Depois de encerrar"), "23514", "ano letivo encerrado nao aceita novas turmas", "turma em ano encerrado");
  assert.equal(okData(await listarAnos(g), "anos").find((a) => a.id === st.ano)?.situacao, "encerrado");
  assert.equal(okData(await listarTurmas(g, st.ano), "turmas do encerrado").length, 1);
  const legado = okData(await g.from("turmas").select("id, ano_letivo_id, nome").eq("id", A.turmaA1), "turma legada");
  assert.deepEqual(legado, [{ id: A.turmaA1, ano_letivo_id: null, nome: M.turmas.A1.nome }]);
});
