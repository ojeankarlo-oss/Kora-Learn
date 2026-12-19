// SEC-13 — SC-011 pela API real (GoTrue + PostgREST), PILOT-READINESS-01.
// Fluxo completo do professor como o produto o faz: questão (helper de produção
// src/lib/questoes.js), avaliação, vínculo, publicação, tentativa do aluno, correção e nota;
// isolamento por turma/escola e fim do acesso após revogação. Selects de leitura vêm
// literalmente de src/lib/api.js (tests/sc004/api-queries.mjs).
import { test, before, after } from "node:test";
import assert from "node:assert/strict";
import { ids, as, ok, expectRows, expectEmpty, expectDenied, RUN_ID } from "./lib/harness.mjs";
import { runQuery } from "./sc004/api-queries.mjs";
import { inserirQuestao } from "../../../src/lib/questoes.js";

const A = ids.tenant("A");
const TAG = `STG SC011 ${RUN_ID}`;
const RLS_Q = 'new row violates row-level security policy for table "questoes"';
let atribuicao; let qObj; let qDiss; let prova; let tentativa; let respostaDiss;

before(async () => {
  const g = await as("gestorA");
  atribuicao = ok(await g.rpc("create_teacher_assignment", { p_teacher_user_id: ids.user("profA1"), p_class_id: ids.turma("A1"), p_subject_id: ids.disciplina("A") }), "gestão atribui profA1 -> A1/Mat A");
});
after(async () => {
  if (!atribuicao) return;
  const g = await as("gestorA");
  assert.equal(ok(await g.rpc("revoke_teacher_assignment", { p_assignment_id: atribuicao }), "revoga atribuição da suíte 13"), true);
});

const base = { tenant_id: A, disciplina_id: ids.disciplina("A"), tipo: "objetiva", dificuldade: "facil", alternativas: [{ id: "a", texto: "1" }, { id: "b", texto: "2" }], resposta_correta: "b", pontos: 2 };

test("SEC-13-01 reproduz o defeito: chamada antiga (sem criado_por) e insert com RETURNING são negados", async () => {
  const p = await as("profA1");
  expectDenied(await p.from("questoes").insert({ ...base, enunciado: `${TAG} antigo` }).select().single(), "42501", RLS_Q, "sem criado_por (chamada antiga)");
  expectDenied(await p.from("questoes").insert({ ...base, enunciado: `${TAG} returning`, criado_por: ids.user("profA1") }).select().single(), "42501", RLS_Q, "com criado_por, mas RETURNING no mesmo comando");
  expectEmpty(await (await as("gestorA")).from("questoes").select("id").like("enunciado", `${TAG}%`), "nada gravado pelas tentativas negadas");
});

test("SEC-13-02 helper de produção cria objetiva e dissertativa e relê com o autor", async () => {
  const p = await as("profA1");
  const comum = { tenantId: A, disciplinaId: ids.disciplina("A"), criadoPor: ids.user("profA1"), dificuldade: "facil" };
  const o = await inserirQuestao(p, { ...comum, enunciado: `${TAG} objetiva`, tipo: "objetiva", alternativas: base.alternativas, respostaCorreta: "b", pontos: 2 });
  const d = await inserirQuestao(p, { ...comum, enunciado: `${TAG} dissertativa`, tipo: "dissertativa", alternativas: [], respostaEsperada: "qualquer", pontos: 3 });
  assert.equal(o.criado_por, ids.user("profA1"));
  assert.equal(d.criado_por, ids.user("profA1"));
  assert.equal(o.resposta_correta, "b");
  qObj = o.id; qDiss = d.id;
  expectEmpty(await (await as("alunoA1")).from("questoes").select("id").in("id", [qObj, qDiss]), "aluno não lê questões nem gabarito");
  expectEmpty(await (await as("profA2")).from("questoes").select("id").in("id", [qObj, qDiss]), "outro professor não lê questão alheia");
  // Autor falso continua negado.
  await assert.rejects(inserirQuestao(p, { ...comum, criadoPor: ids.user("profA2"), enunciado: `${TAG} falso`, tipo: "objetiva", alternativas: base.alternativas, respostaCorreta: "b", pontos: 1 }),
    (e) => e.code === "42501" && e.message === RLS_Q);
});

test("SEC-13-03 professor cria, vincula e publica avaliação da própria turma; lista pelo select do produto", async () => {
  assert.ok(qObj && qDiss, "questões da etapa anterior");
  const p = await as("profA1");
  const av = ok(await p.from("avaliacoes").insert({
    tenant_id: A, curso_id: ids.curso("A"), disciplina_id: ids.disciplina("A"), turma_id: ids.turma("A1"), titulo: `${TAG} prova`,
    modo_aplicacao: "presencial", regra_liberacao: "manual", intervalo_dias: 0, tentativas_permitidas: 1, nota_minima: 60,
    quantidade_questoes: 2, criado_por: ids.user("profA1"),
  }).select().single(), "criarAvaliacao");
  assert.equal(av.situacao, "rascunho");
  prova = av.id;
  ok(await p.from("avaliacao_questoes").delete().eq("avaliacao_id", prova), "vincular: limpar");
  assert.equal(ok(await p.from("avaliacao_questoes").insert([{ avaliacao_id: prova, questao_id: qObj, ordem: 0 }, { avaliacao_id: prova, questao_id: qDiss, ordem: 1 }]).select(), "vincular").length, 2);
  assert.equal(ok(await p.from("avaliacoes").update({ situacao: "publicada" }).eq("id", prova).select().single(), "publicar").situacao, "publicada");
  const lista = ok(await runQuery(p, "listarAvaliacoesDisciplina").eq("disciplina_id", ids.disciplina("A")), "listarAvaliacoesDisciplina");
  const minha = lista.find((x) => x.id === prova);
  assert.ok(minha, "avaliação listada para o professor");
  assert.equal(minha.avaliacao_questoes.length, 2);
  expectDenied(await p.from("avaliacoes").insert({ tenant_id: A, curso_id: ids.curso("A"), disciplina_id: ids.disciplina("A"), turma_id: ids.turma("A2"), titulo: `${TAG} intrusa`, modo_aplicacao: "presencial", regra_liberacao: "manual", criado_por: ids.user("profA1") }).select().single(),
    "42501", 'new row violates row-level security policy for table "avaliacoes"', "avaliação em turma sem atribuição");
});

test("SEC-13-04 aluno da turma realiza; objetiva corrigida automaticamente; segunda tentativa negada", async () => {
  assert.ok(prova, "avaliação publicada");
  const a = await as("alunoA1");
  assert.ok(JSON.stringify(ok(await a.rpc("avaliacoes_disponiveis_aluno"), "disponíveis")).includes(prova), "prova disponível ao aluno da turma");
  const t = ok(await a.rpc("iniciar_tentativa_avaliacao", { p_avaliacao_id: prova, p_matricula_id: ids.matricula("alunoA1") }), "iniciar");
  assert.equal(Number(t.nota_maxima), 5);
  tentativa = t.id;
  const r = ok(await a.rpc("enviar_tentativa_avaliacao", { p_tentativa_id: tentativa, p_respostas: [{ questao_id: qObj, alternativa_id: "b" }, { questao_id: qDiss, resposta_texto: "Resposta sintética" }] }), "enviar");
  assert.deepEqual({ situacao: r.situacao, nota: Number(r.nota), pendentes: Number(r.pendentes_correcao) }, { situacao: "enviada", nota: 2, pendentes: 1 });
  const again = await a.rpc("iniciar_tentativa_avaliacao", { p_avaliacao_id: prova, p_matricula_id: ids.matricula("alunoA1") });
  assert.ok(again.error && again.error.message === "Limite de tentativas atingido", `segunda tentativa: ${again.error?.message ?? "aceita"}`);
  const a2 = await a2Denied();
  assert.ok(a2.error && a2.error.message === "Matrícula inválida para esta avaliação", `aluno de A2: ${a2.error?.message ?? "aceito"}`);
});
async function a2Denied() {
  return (await as("alunoA2")).rpc("iniciar_tentativa_avaliacao", { p_avaliacao_id: prova, p_matricula_id: ids.matricula("alunoA2") });
}

test("SEC-13-05 professor vê respostas pelo select do produto, corrige dentro do limite; aluno vê nota", async () => {
  assert.ok(tentativa, "tentativa enviada");
  const p = await as("profA1");
  const ts = ok(await runQuery(p, "tentativasAvaliacao").eq("avaliacao_id", prova), "tentativasAvaliacao");
  assert.equal(ts.length, 1);
  assert.equal(ts[0].avaliacao_respostas.length, 2);
  respostaDiss = ts[0].avaliacao_respostas.find((x) => x.questao_id === qDiss).id;
  const fora = await p.rpc("corrigir_resposta_avaliacao", { p_resposta_id: respostaDiss, p_pontos: 3.5, p_comentario: null });
  assert.ok(fora.error && fora.error.message === "Pontuação fora do limite da questão", `fora do limite: ${fora.error?.message ?? "aceito"}`);
  const c = ok(await p.rpc("corrigir_resposta_avaliacao", { p_resposta_id: respostaDiss, p_pontos: 2.5, p_comentario: "STG ok" }), "corrigir");
  assert.equal(c.situacao, "corrigida");
  assert.equal(Number(c.percentual), 90);
  const t = expectRows(await (await as("alunoA1")).from("avaliacao_tentativas").select("nota,percentual,aprovada,situacao").eq("id", tentativa), 1, "aluno vê tentativa");
  assert.deepEqual({ nota: Number(t[0].nota), percentual: Number(t[0].percentual), aprovada: t[0].aprovada, situacao: t[0].situacao }, { nota: 4.5, percentual: 90, aprovada: true, situacao: "corrigida" });
});

test("SEC-13-06 isolamento: outro professor da mesma disciplina, Escola B e aluno de outra turma", async () => {
  assert.ok(respostaDiss, "resposta corrigível");
  const pA2 = await as("profA2");
  expectEmpty(await pA2.from("avaliacoes").select("id").eq("id", prova), "profA2 não vê prova de A1");
  expectEmpty(await pA2.from("avaliacao_tentativas").select("id").eq("id", tentativa), "profA2 não vê tentativa de A1");
  expectDenied(await pA2.rpc("corrigir_resposta_avaliacao", { p_resposta_id: respostaDiss, p_pontos: 0, p_comentario: null }), "42501", "Professor sem assignment exato para corrigir resposta", "profA2 corrige A1");
  const pB = await as("profB1");
  expectEmpty(await pB.from("avaliacoes").select("id").eq("id", prova), "Escola B não vê prova");
  expectEmpty(await (await as("alunoA2")).from("avaliacao_tentativas").select("id").eq("id", tentativa), "aluno de A2 não vê nota de A1");
});

test("SEC-13-07 revogação encerra o acesso do professor à avaliação", async () => {
  assert.ok(atribuicao && prova, "estado anterior");
  const g = await as("gestorA");
  assert.equal(ok(await g.rpc("revoke_teacher_assignment", { p_assignment_id: atribuicao }), "revogar"), true);
  atribuicao = null;
  const p = await as("profA1");
  expectEmpty(await p.from("avaliacoes").select("id").eq("id", prova), "revogado não vê prova");
  expectDenied(await p.rpc("corrigir_resposta_avaliacao", { p_resposta_id: respostaDiss, p_pontos: 3, p_comentario: null }), "42501", "Professor sem assignment exato para corrigir resposta", "revogado não corrige");
  await assert.rejects(inserirQuestao(p, { tenantId: A, disciplinaId: ids.disciplina("A"), criadoPor: ids.user("profA1"), enunciado: `${TAG} pós-revogação`, tipo: "objetiva", dificuldade: "facil", alternativas: base.alternativas, respostaCorreta: "b", pontos: 1 }),
    (e) => e.code === "42501" && e.message === RLS_Q);
});
