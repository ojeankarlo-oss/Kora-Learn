// STAGING-SC004-02 — Issue #15 (PGRST201): executa pela API REAL as consultas de
// src/lib/api.js que tinham embeds ambíguos. As strings de select são EXTRAÍDAS do
// próprio api.js em tempo de execução (não são cópias), então este teste acompanha o
// código de produção. Cada consulta roda com o papel que a usa na interface e verifica
// ausência de erro, formato dos embeds e isolamento Escola A x Escola B.
// Roda depois de 11-sc004-journeys (que cria aulas/presenças de A1).
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { M, as, ids } from "../lib/harness.mjs";

const API = readFileSync(new URL("../../../../src/lib/api.js", import.meta.url), "utf8");

/** Extrai o n-ésimo par from(<tabela>) + select(<literal>) do corpo de `export async function nome(`. */
function querySpec(fn, nth = 0) {
  const start = API.indexOf(`export async function ${fn}(`);
  assert.ok(start >= 0, `função ${fn} não encontrada em api.js`);
  const next = API.indexOf("\nexport ", start + 10);
  const body = API.slice(start, next < 0 ? undefined : next);
  const rx = /\.from\(\s*"([a-z_]+)"\s*\)\s*\.select\(\s*(?:"([^"]*)"|`([^`]*)`)/g;
  const all = [...body.matchAll(rx)];
  assert.ok(all[nth], `${fn}: select #${nth} não encontrado`);
  const select = (all[nth][2] ?? all[nth][3]).replace(/\s+/g, " ").trim();
  assert.ok(!select.includes("${"), `${fn}: select não literal`);
  return { table: all[nth][1], select };
}

function rows(res, label) {
  if (res.error) assert.fail(`${label}: ${res.error.code} ${res.error.message}`);
  assert.ok(Array.isArray(res.data), `${label}: retorno não é lista`);
  return res.data;
}
const NOMES_B = [M.tenants.B.nome, M.users.alunoB1.nome, M.users.profB1.nome, M.turmas.B1.nome, M.cursos.B.nome, M.disciplinas.B.nome];
const semB = (data, label) => {
  const txt = JSON.stringify(data);
  for (const n of NOMES_B) assert.ok(!txt.includes(n), `${label}: contém "${n}" da Escola B`);
};
const run = (client, fn, nth = 0) => { const q = querySpec(fn, nth); return client.from(q.table).select(q.select); };

test("E1 meusCursos (aluno A1): matrícula, unidade, curso, disciplinas, aulas, progresso", async () => {
  const aluno = await as("alunoA1");
  const data = rows(await run(aluno, "meusCursos").eq("usuario_id", ids.user("alunoA1")), "meusCursos");
  assert.ok(data.length >= 1, "aluno A1 tem matrícula");
  const m = data[0];
  assert.equal(m.curso?.nome, M.cursos.A.nome, "embed curso");
  assert.equal(m.unidade?.nome, M.unidades.A.nome, "embed unidade");
  assert.ok(Array.isArray(m.curso.disciplinas) && m.curso.disciplinas.some((d) => d.nome === M.disciplinas.A.nome), "embed disciplinas do curso");
  assert.ok(m.curso.disciplinas.every((d) => Array.isArray(d.aulas)), "embed aulas por disciplina");
  semB(data, "meusCursos");
});

test("E2 listarLeads e listarMatriculas (gestor A) sem ambiguidade e só da Escola A", async () => {
  const g = await as("gestorA");
  const leads = rows(await run(g, "listarLeads").order("created_at", { ascending: false }).limit(50), "listarLeads");
  semB(leads, "listarLeads");
  const mats = rows(await run(g, "listarMatriculas").order("created_at", { ascending: false }).limit(200), "listarMatriculas");
  const alunos = mats.map((m) => m.aluno?.nome).filter(Boolean).sort();
  assert.ok(alunos.includes(M.users.alunoA1.nome) && alunos.includes(M.users.alunoA2.nome), "alunos da Escola A presentes");
  assert.ok(mats.every((m) => m.curso?.nome && m.unidade?.nome), "embeds curso/unidade preenchidos");
  semB(mats, "listarMatriculas");
  const gB = await as("gestorB");
  const matsB = rows(await run(gB, "listarMatriculas"), "listarMatriculas B");
  assert.deepEqual(matsB.map((m) => m.aluno?.nome), [M.users.alunoB1.nome], "gestor B só vê a própria matrícula");
});

test("E3 Chamada do gestor: turmas com curso e disciplinas; alunos da turma", async () => {
  const g = await as("gestorA");
  const turmas = rows(await run(g, "minhasTurmasParaChamada").eq("ativa", true).order("nome"), "minhasTurmasParaChamada");
  assert.deepEqual(turmas.map((t) => t.id).sort(), [ids.turma("A1"), ids.turma("A2"), M.sc004.turmas.A3.id].sort());
  const a1 = turmas.find((t) => t.id === ids.turma("A1"));
  assert.equal(a1.curso?.nome, M.cursos.A.nome);
  assert.deepEqual(a1.curso.disciplinas.map((d) => d.id).sort(), [ids.disciplina("A"), M.sc004.disciplinas.A_port.id].sort());
  const alunos = rows(await run(g, "alunosDaTurma").eq("turma_id", ids.turma("A1")).eq("situacao", "ativa"), "alunosDaTurma");
  assert.deepEqual(alunos.map((x) => x.usuario?.nome).sort(), [M.users.alunoA1.nome, M.users.alunoA1b.nome].sort());
});

test("E4 histórico de aulas com presenças (gestor A em A1; professor A2 em A2; professor B não vê A)", async () => {
  const g = await as("gestorA");
  const hist = rows(await run(g, "historicoAulasTurma").eq("turma_id", ids.turma("A1")).order("data_aula", { ascending: false }), "historico gestor");
  assert.ok(hist.length >= 1, "há aulas em A1");
  assert.ok(hist.every((r) => Array.isArray(r.presencas)), "embed presencas");
  assert.ok(hist.some((r) => r.presencas.length > 0), "alguma aula com presenças");
  const pA2 = await as("profA2");
  const h2 = rows(await run(pA2, "historicoAulasTurma").eq("turma_id", ids.turma("A2")), "historico professor A2");
  assert.ok(h2.length >= 1 && h2.every((r) => Array.isArray(r.presencas)), "professor atribuído vê o histórico da própria turma");
  const pB = await as("profB1");
  const hB = rows(await run(pB, "historicoAulasTurma").eq("turma_id", ids.turma("A1")), "historico prof B em A1");
  assert.equal(hB.length, 0, "professor da Escola B não vê aulas da Escola A");
});

test("E5 avaliações e respostas (gestor A): embeds sem ambiguidade", async () => {
  const g = await as("gestorA");
  const avs = rows(await run(g, "listarAvaliacoesDisciplina").eq("disciplina_id", ids.disciplina("A")), "listarAvaliacoesDisciplina");
  assert.ok(avs.length >= 1 && avs.every((a) => Array.isArray(a.avaliacao_questoes)), "embed avaliacao_questoes");
  assert.ok(avs.some((a) => a.avaliacao_questoes.length === 2), "avaliações sintéticas com 2 questões");
  semB(avs, "avaliacoes");
  const tent = rows(await run(g, "tentativasAvaliacao").eq("avaliacao_id", ids.avaliacao("A1_fluxo")), "tentativasAvaliacao");
  assert.ok(tent.every((t) => Array.isArray(t.avaliacao_respostas)), "embed avaliacao_respostas");
});

test("E6 materiais e avisos do aluno (aluno A1): turma embutida; nada da Escola B nem de A2", async () => {
  const aluno = await as("alunoA1");
  const turmaIds = [ids.turma("A1")];
  const mat = rows(await run(aluno, "materiaisEAvisosDoAluno", 1).in("turma_id", turmaIds), "materiais do aluno");
  const avi = rows(await run(aluno, "materiaisEAvisosDoAluno", 2).in("turma_id", turmaIds), "avisos do aluno");
  assert.ok(mat.length >= 1 && mat.every((x) => x.turma?.nome === M.turmas.A1.nome), "embed turma em materiais");
  assert.ok(avi.length >= 1 && avi.every((x) => x.turma?.nome === M.turmas.A1.nome), "embed turma em avisos");
  const outra = rows(await run(aluno, "materiaisEAvisosDoAluno", 1).in("turma_id", [ids.turma("A2"), ids.turma("B1")]), "materiais de outras turmas");
  assert.equal(outra.length, 0, "aluno não vê materiais de A2 nem de B1");
});
