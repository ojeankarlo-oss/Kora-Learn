// PKG-3 — SC-012 (notas, médias e boletim) pela API REAL do stack descartável
// (GoTrue + PostgREST + Postgres). Cada chamada é a de src/lib/apiNotas.js.
// Negações exigem SQLSTATE e mensagem exatos. Executa UMA vez por stack:
//   ano "PKG-3 API 2039" — jornada completa (lançamento, frequência, boletim, fechamento,
//   correção justificada, revogação);
//   ano "PKG-3 UI 2040" — preparado para a jornada de interface (P1 fechado com nota, P2 aberto).
import { test } from "node:test";
import assert from "node:assert/strict";
import { M, as, anon, ids, signUp, RUN_ID, saveState } from "../lib/harness.mjs";

const GESTAO = "gestao ativa da escola requerida";
const SEM_ATRIB = "professor sem atribuicao ativa nesta turma e disciplina";
const BOLETIM_NEGADO = "boletim nao disponivel";
const A = { curso: ids.curso("A"), unidade: M.unidades.A.id, mat: ids.disciplina("A") };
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
// apiNotas.js
const lancar = (c, mat, per, instr, nota) => c.rpc("lancar_nota", { p_matricula_id: mat, p_disciplina_id: A.mat, p_periodo_letivo_id: per, p_instrumento: instr, p_nota: nota });
const boletim = (c, mat) => c.rpc("boletim_matricula", { p_matricula_id: mat });
const fechar = (c, per) => c.rpc("fechar_periodo_letivo", { p_periodo_letivo_id: per });
const corrigir = (c, nota, valor, just) => c.rpc("corrigir_nota_fechada", { p_nota_id: nota, p_nova_nota: valor, p_justificativa: just });
const diario = (c, turma, per) => c.from("notas").select("id, matricula_id, aluno_id, instrumento, nota, origem, updated_at")
  .eq("turma_id", turma).eq("disciplina_id", A.mat).eq("periodo_letivo_id", per).order("instrumento");

async function prepararAno(g, nome, inicio, fim, p1, p2, turmaNome, nEst, prof) {
  const ano = okData(await g.rpc("criar_ano_letivo", { p_nome: nome, p_data_inicio: inicio, p_data_fim: fim, p_regime: "semestral", p_oferta: "regular" }), `${nome} ano`);
  const per1 = okData(await g.rpc("criar_periodo_letivo", { p_ano_letivo_id: ano, p_ordem: 1, p_nome: "1º semestre", p_data_inicio: p1[0], p_data_fim: p1[1] }), "P1");
  const per2 = okData(await g.rpc("criar_periodo_letivo", { p_ano_letivo_id: ano, p_ordem: 2, p_nome: "2º semestre", p_data_inicio: p2[0], p_data_fim: p2[1] }), "P2");
  const turma = okData(await g.rpc("criar_turma", { p_ano_letivo_id: ano, p_curso_id: A.curso, p_unidade_id: A.unidade, p_nome: turmaNome, p_max_alunos: null, p_data_inicio: null, p_data_fim: null }), "turma");
  const est = [];
  for (let n = 1; n <= nEst; n += 1) {
    const email = `pkg3-${turmaNome.replace(/\W+/g, "").toLowerCase()}-${n}-${RUN_ID}@kora-staging.invalid`;
    const r = okData(await g.rpc("cadastrar_estudante", { p_nome: `${turmaNome} Estudante ${n}`, p_email: email, p_cpf: null, p_telefone: null, p_unidade_id: A.unidade }), "cadastro");
    const matricula = okData(await g.rpc("matricular_estudante", { p_aluno_id: r.aluno_id, p_turma_id: turma }), "matrícula");
    est.push({ ...r, email, matricula, nome: `${turmaNome} Estudante ${n}` });
  }
  const atribuicao = okData(await g.rpc("create_teacher_assignment", { p_professor_id: ids.user(prof), p_turma_id: turma, p_disciplina_id: A.mat }), "atribuição");
  return { ano, per1, per2, turma, est, atribuicao };
}

test("N1 gestão configura regras no planejamento; congeladas após o início", async () => {
  const g = await as("gestorA");
  Object.assign(st, await prepararAno(g, "PKG-3 API 2039", "2039-02-01", "2039-12-15", ["2039-02-01", "2039-06-30"], ["2039-07-01", "2039-12-15"], "PKG-3 Turma API", 2, "profA1"));
  denied(await lancar(await as("profA1"), st.est[0].matricula, st.per1, "Prova 1", 7), "23514", "notas so podem ser lancadas com o ano letivo em andamento", "nota no planejamento");
  assert.equal(okData(await g.rpc("configurar_regras_avaliacao", { p_ano_letivo_id: st.ano, p_nota_minima: 6, p_frequencia_minima: 75, p_exige_frequencia: true }), "regras"), true);
  denied(await (await as("profA1")).rpc("configurar_regras_avaliacao", { p_ano_letivo_id: st.ano, p_nota_minima: 5, p_frequencia_minima: 70, p_exige_frequencia: true }), "42501", GESTAO, "professor configura");
  okData(await g.rpc("alterar_situacao_ano_letivo", { p_ano_letivo_id: st.ano, p_situacao: "em_andamento" }), "inicia ano");
  denied(await g.rpc("configurar_regras_avaliacao", { p_ano_letivo_id: st.ano, p_nota_minima: 5, p_frequencia_minima: 75, p_exige_frequencia: true }), "23514", "regras de avaliacao congeladas apos o inicio do ano letivo", "regras congeladas");

  // Responsável vinculado ao estudante 1 e contas do estudante 1 e do responsável (convite).
  const r = okData(await g.rpc("criar_responsavel", { p_nome: "PKG-3 Responsável", p_email: `pkg3-resp-${RUN_ID}@kora-staging.invalid`, p_cpf: null, p_telefone: null, p_unidade_id: A.unidade }), "responsável");
  okData(await g.rpc("criar_vinculo_responsavel", { p_responsavel_id: r.responsavel_id, p_aluno_id: st.est[0].aluno_id, p_parentesco: "mae", p_principal: true, p_autorizado_retirar: false }), "vínculo");
  st.resp = await signUp(`pkg3-resp-${RUN_ID}@kora-staging.invalid`);
  assert.equal(okData(await st.resp.client.rpc("vincular_minha_conta", { p_convite: r.convite }), "vincular resp"), true);
  st.aluno1 = await signUp(st.est[0].email);
  assert.equal(okData(await st.aluno1.client.rpc("vincular_minha_conta", { p_convite: st.est[0].convite }), "vincular aluno"), true);
  st.aluno2 = await signUp(st.est[1].email);
  assert.equal(okData(await st.aluno2.client.rpc("vincular_minha_conta", { p_convite: st.est[1].convite }), "vincular aluno 2"), true);
});

test("N2 professor atribuído lança; sem atribuição, gestão, aluno, outra escola e anon são recusados", async () => {
  const p = await as("profA1");
  const [e1, e2] = st.est;
  st.nProva1 = okData(await lancar(p, e1.matricula, st.per1, "Prova 1", 7.5), "prova 1");
  assert.equal(okData(await lancar(p, e1.matricula, st.per1, "prova 1", 7), "mesmo instrumento atualiza"), st.nProva1);
  st.nTrab = okData(await lancar(p, e1.matricula, st.per1, "Trabalho", 8.25), "trabalho");
  okData(await lancar(p, e2.matricula, st.per1, "Prova 1", 4), "e2 P1");
  denied(await lancar(p, e1.matricula, st.per1, "Extra", 10.5), "22023", "nota deve estar entre 0 e 10 com ate duas casas decimais", "nota > 10");
  denied(await lancar(await as("profA2"), e1.matricula, st.per1, "X", 5), "42501", SEM_ATRIB, "professor sem atribuição");
  denied(await lancar(await as("gestorA"), e1.matricula, st.per1, "X", 5), "42501", SEM_ATRIB, "gestão lança");
  denied(await lancar(st.aluno1.client, e1.matricula, st.per1, "X", 10), "42501", SEM_ATRIB, "aluno lança");
  denied(await lancar(await as("gestorB"), e1.matricula, st.per1, "X", 10), "42501", SEM_ATRIB, "outra escola lança");
  denied(await lancar(anon(), e1.matricula, st.per1, "X", 10), "42501", "permission denied for function lancar_nota", "anon lança");
  const linhas = okData(await diario(p, st.turma, st.per1), "diário");
  assert.deepEqual(linhas.map((n) => `${n.instrumento}:${n.nota}`).sort(), ["Prova 1:4", "Prova 1:7", "Trabalho:8.25"]);
  assert.ok(linhas.every((n) => n.origem === "manual"));
});

test("N3 frequência do período (SC-010) registrada pelo professor atribuído", async () => {
  const p = await as("profA1");
  const aulas = [["2039-03-01", "presente"], ["2039-03-08", "ausente"], ["2039-03-15", "justificada"], ["2039-08-02", "presente"]];
  for (const [data, situacao] of aulas) {
    const reg = okData(await p.from("registros_aula").insert({ tenant_id: ids.tenant("A"), turma_id: st.turma, disciplina_id: A.mat, professor_id: ids.user("profA1"), data_aula: data }).select("id").single(), `aula ${data}`);
    okData(await p.from("presencas").insert({ tenant_id: ids.tenant("A"), registro_aula_id: reg.id, usuario_id: st.est[0].aluno_id, situacao }).select("id"), `presença ${data}`);
    okData(await p.from("presencas").insert({ tenant_id: ids.tenant("A"), registro_aula_id: reg.id, usuario_id: st.est[1].aluno_id, situacao: "presente" }).select("id"), `presença e2 ${data}`);
  }
  okData(await lancar(p, st.est[0].matricula, st.per2, "Prova 2", 6.5), "P2 e1");
  okData(await lancar(p, st.est[1].matricula, st.per2, "Prova 2", 5), "P2 e2");
});

test("N4 boletim: aluno próprio, responsável vinculado e gestão; demais recusados", async () => {
  const [e1, e2] = st.est;
  const b = okData(await boletim(st.aluno1.client, e1.matricula), "boletim do aluno");
  assert.equal(b.aluno, e1.nome);
  const d = b.disciplinas.find((x) => x.disciplina_id === A.mat);
  assert.equal(d.periodos[0].media, 7.63);
  assert.equal(d.periodos[0].faltas, 1);
  assert.equal(d.periodos[0].aulas_registradas, 3);
  assert.equal(d.periodos[0].frequencia, 66.67);
  assert.equal(d.periodos[1].frequencia, 100);
  assert.equal(d.media_final, null);
  assert.equal(b.resultado, "em_curso");
  assert.equal(okData(await boletim(st.resp.client, e1.matricula), "responsável").aluno, e1.nome);
  assert.equal(okData(await boletim(await as("gestorA"), e2.matricula), "gestão").aluno, e2.nome);
  denied(await boletim(st.aluno2.client, e1.matricula), "42501", BOLETIM_NEGADO, "aluno de outro");
  denied(await boletim(st.resp.client, e2.matricula), "42501", BOLETIM_NEGADO, "responsável não vinculado ao aluno");
  denied(await boletim(await as("alunoA1"), e1.matricula), "42501", BOLETIM_NEGADO, "aluno da carga inicial");
  denied(await boletim(await as("gestorB"), e1.matricula), "42501", BOLETIM_NEGADO, "outra escola");
  denied(await boletim(await as("profA1"), e1.matricula), "42501", BOLETIM_NEGADO, "professor");
  denied(await boletim(anon(), e1.matricula), "42501", "permission denied for function boletim_matricula", "anon");
  // Leitura direta: cada um só vê o permitido.
  assert.equal(okData(await st.aluno1.client.from("notas").select("id"), "aluno lê").length, 3);
  assert.equal(okData(await st.aluno2.client.from("notas").select("id").eq("aluno_id", e1.aluno_id), "aluno lê outro").length, 0);
  assert.equal(okData(await st.resp.client.from("notas").select("id"), "responsável lê").length, 3);
  assert.equal(okData(await (await as("gestorB")).from("notas").select("id"), "B lê").length, 0);
});

test("N5 fechamento em ordem; professor não altera fechado; correção só com justificativa e trilha", async () => {
  const g = await as("gestorA");
  denied(await fechar(await as("profA1"), st.per1), "42501", GESTAO, "professor fecha");
  denied(await fechar(g, st.per2), "23514", "feche antes os periodos anteriores", "fora de ordem");
  assert.equal(okData(await fechar(g, st.per1), "fecha P1"), true);
  denied(await fechar(g, st.per1), "23505", "periodo ja fechado", "refechar");
  denied(await lancar(await as("profA1"), st.est[0].matricula, st.per1, "Trabalho", 10), "23514", "periodo fechado: correcao somente pela gestao com justificativa", "professor altera fechado");
  denied(await corrigir(await as("profA1"), st.nTrab, 9, "Erro de digitação na planilha"), "42501", GESTAO, "professor corrige");
  denied(await corrigir(g, st.nTrab, 9, "erro"), "22023", "justificativa obrigatoria (minimo 15 caracteres)", "sem justificativa");
  denied(await corrigir(await as("gestorB"), st.nTrab, 9, "Erro de digitação na planilha"), "23514", "nota nao encontrada nesta escola", "outra escola corrige");
  assert.equal(okData(await corrigir(g, st.nTrab, 9, "Erro de digitação na planilha"), "correção"), true);
  const trilha = okData(await g.from("notas_correcoes").select("nota_id, valor_anterior, valor_novo, justificativa").eq("nota_id", st.nTrab), "trilha");
  assert.deepEqual(trilha, [{ nota_id: st.nTrab, valor_anterior: 8.25, valor_novo: 9, justificativa: "Erro de digitação na planilha" }]);
  assert.equal(okData(await (await as("profA1")).from("notas_correcoes").select("id"), "professor lê trilha").length, 0);
  const ins = await g.from("notas_correcoes").insert({ tenant_id: ids.tenant("A"), nota_id: st.nTrab, valor_anterior: 9, valor_novo: 10, justificativa: "Tentativa de forjar a trilha", corrigido_por: ids.user("gestorA") });
  denied(ins, "42501", "permission denied for table notas_correcoes", "trilha forjada");
});

test("N6 médias finais após fechar todos os períodos; sem reprovação automática", async () => {
  const g = await as("gestorA");
  assert.equal(okData(await fechar(g, st.per2), "fecha P2"), true);
  const b1 = okData(await boletim(st.aluno1.client, st.est[0].matricula), "boletim final e1");
  const d1 = b1.disciplinas.find((x) => x.disciplina_id === A.mat);
  assert.equal(d1.periodos[0].media, 8);
  assert.equal(d1.media_final, 7.25);
  assert.equal(d1.frequencia_final, 75);
  assert.equal(d1.situacao, "aprovado_na_disciplina");
  const b2 = okData(await boletim(g, st.est[1].matricula), "boletim final e2");
  const d2 = b2.disciplinas.find((x) => x.disciplina_id === A.mat);
  assert.equal(d2.media_final, 4.5);
  assert.equal(d2.frequencia_final, 100);
  assert.equal(d2.situacao, "abaixo_da_media");
  assert.equal(b2.resultado, "pendente_de_analise");
  assert.doesNotMatch(JSON.stringify([b1, b2]), /reprovad/);
});

test("N7 revogação do professor tira lançamento e leitura", async () => {
  const g = await as("gestorA");
  okData(await g.rpc("revoke_teacher_assignment", { p_assignment_id: st.atribuicao }), "revoga");
  const p = await as("profA1");
  assert.equal(okData(await diario(p, st.turma, st.per1), "diário após revogação").length, 0);
  denied(await p.rpc("periodos_da_turma", { p_turma_id: st.turma }), "42501", "turma nao disponivel", "períodos após revogação");
});

test("N8 prepara ano da jornada de interface (P1 fechado com nota; P2 aberto)", async () => {
  const g = await as("gestorA");
  const ui = await prepararAno(g, "PKG-3 UI 2040", "2040-02-01", "2040-12-15", ["2040-02-01", "2040-06-30"], ["2040-07-01", "2040-12-15"], "PKG-3 Turma UI", 1, "profA2");
  okData(await g.rpc("alterar_situacao_ano_letivo", { p_ano_letivo_id: ui.ano, p_situacao: "em_andamento" }), "inicia ano UI");
  okData(await lancar(await as("profA2"), ui.est[0].matricula, ui.per1, "Prova UI P1", 5), "nota P1 UI");
  okData(await fechar(g, ui.per1), "fecha P1 UI");
  saveState("sc012", { ano: ui.ano, turma: ui.turma, aluno: ui.est[0].nome });
});
