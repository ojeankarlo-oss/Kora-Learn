// SC-011 (PILOT-READINESS-01): contrato do cliente na criação de questão pelo professor.
// O comportamento do banco que motiva este contrato é provado em
// tests/school/sql/sc011_teacher_question_qa.sql (mesmas migrations do CI).
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { inserirQuestao, montarPayloadQuestao, CAMPOS_QUESTAO } from "../../src/lib/questoes.js";

const ID = "99999999-0000-4000-8000-0000000000a1";
const DADOS = {
  tenantId: "t-1", disciplinaId: "d-1", criadoPor: "u-prof", enunciado: "Quanto é 1+1?", tipo: "objetiva",
  dificuldade: "facil", alternativas: [{ id: "a", texto: "1" }, { id: "b", texto: "2" }], respostaCorreta: "b",
  respostaEsperada: null, pontos: "2",
};

// Cliente falso: registra a cadeia de chamadas; insert() devolve um "thenable" que
// falha o teste se alguém encadear .select() (RETURNING no mesmo comando).
function fakeClient({ insertErrors = [], selectResults = [] } = {}) {
  const calls = [];
  return {
    calls,
    from(table) {
      return {
        insert(payload) {
          calls.push({ op: "insert", table, payload });
          const result = { data: null, error: insertErrors.shift() ?? null };
          return {
            select() { throw new Error("insert().select(): RETURNING no mesmo comando é negado pela policy de SELECT"); },
            then(resolve, reject) { return Promise.resolve(result).then(resolve, reject); },
          };
        },
        select(campos) {
          const q = { op: "select", table, campos, filtros: [] };
          calls.push(q);
          const chain = {
            eq(col, val) { q.filtros.push([col, val]); return chain; },
            single() { return Promise.resolve(selectResults.shift() ?? { data: null, error: { code: "PGRST116", message: "0 rows" } }); },
          };
          return chain;
        },
      };
    },
  };
}

test("payload sempre leva id gerado no cliente e criado_por do autor", () => {
  const p = montarPayloadQuestao({ ...DADOS, id: ID });
  assert.equal(p.id, ID);
  assert.equal(p.criado_por, "u-prof");
  assert.equal(p.tenant_id, "t-1");
  assert.equal(p.disciplina_id, "d-1");
  assert.equal(p.pontos, 2);
  assert.equal(p.resposta_correta, "b");
  assert.equal(p.resposta_esperada, null);
});

test("sem autor ou sem id a questão não é montada (fail closed no cliente)", () => {
  assert.throws(() => montarPayloadQuestao({ ...DADOS, id: ID, criadoPor: undefined }), /criado_por/);
  assert.throws(() => montarPayloadQuestao({ ...DADOS, id: undefined }), /sem id/);
});

test("insere sem RETURNING e relê a questão pelo id num segundo comando", async () => {
  const linha = { id: ID, criado_por: "u-prof", resposta_esperada: null };
  const c = fakeClient({ selectResults: [{ data: linha, error: null }] });
  const r = await inserirQuestao(c, DADOS, { novoId: () => ID });
  assert.deepEqual(r, linha);
  assert.deepEqual(c.calls.map((x) => x.op), ["insert", "select"]);
  assert.equal(c.calls[0].table, "questoes");
  assert.equal(c.calls[0].payload.criado_por, "u-prof");
  assert.equal(c.calls[0].payload.id, ID);
  assert.deepEqual(c.calls[1].filtros, [["id", ID]]);
  assert.ok(c.calls[1].campos.startsWith(CAMPOS_QUESTAO));
});

test("erro de RLS no insert é propagado, sem releitura", async () => {
  const negado = { code: "42501", message: 'new row violates row-level security policy for table "questoes"' };
  const c = fakeClient({ insertErrors: [negado] });
  await assert.rejects(inserirQuestao(c, DADOS, { novoId: () => ID }), (e) => e === negado);
  assert.deepEqual(c.calls.map((x) => x.op), ["insert"]);
});

test("releitura negada é propagada (não devolve questão inventada)", async () => {
  const negado = { code: "PGRST116", message: "0 rows" };
  const c = fakeClient({ selectResults: [{ data: null, error: negado }] });
  await assert.rejects(inserirQuestao(c, DADOS, { novoId: () => ID }), (e) => e === negado);
});

test("schema legado sem resposta_esperada: reinsere sem a coluna, mantendo id e criado_por", async () => {
  const semColuna = { code: "PGRST204", message: "Could not find the 'resposta_esperada' column" };
  const c = fakeClient({ insertErrors: [semColuna], selectResults: [{ data: { id: ID }, error: null }] });
  const r = await inserirQuestao(c, DADOS, { novoId: () => ID });
  assert.equal(r.resposta_esperada, null);
  const inserts = c.calls.filter((x) => x.op === "insert");
  assert.equal(inserts.length, 2);
  assert.ok(!("resposta_esperada" in inserts[1].payload));
  assert.equal(inserts[1].payload.criado_por, "u-prof");
  assert.equal(inserts[1].payload.id, ID);
  assert.equal(c.calls.at(-1).campos, CAMPOS_QUESTAO);
});

test("produção usa o helper e a tela do professor envia o autor", () => {
  const api = readFileSync(new URL("../../src/lib/api.js", import.meta.url), "utf8");
  const corpo = api.slice(api.indexOf("export async function criarQuestao("), api.indexOf("export async function listarAvaliacoesDisciplina("));
  assert.match(corpo, /return inserirQuestao\(supabase, dados\);/);
  assert.doesNotMatch(corpo, /\.from\("questoes"\)/);
  const tela = readFileSync(new URL("../../src/AvaliacoesProfessor.jsx", import.meta.url), "utf8");
  const chamada = tela.slice(tela.indexOf("await criarQuestao({"), tela.indexOf("});", tela.indexOf("await criarQuestao({")));
  assert.match(chamada, /criadoPor: perfil\.id,/);
});
