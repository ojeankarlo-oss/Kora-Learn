// PKG-3 — regras puras e contratos de notas, médias e boletim (SC-012). Autorização,
// cálculo oficial e auditoria são testados no PostgreSQL descartável
// (tests/school/sql/sc012_notas_boletim_qa.sql).
import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import {
  formatarNota, formatarFrequencia, lerNota, mediaPrevia, mensagemErroNotas, MENSAGENS,
  rotuloResultado, rotuloSituacaoDisciplina, SITUACOES_DISCIPLINA, RESULTADOS,
} from "../../src/lib/boletim.js";

const ler = (p) => fs.readFileSync(new URL(p, import.meta.url), "utf8");
const migration = ler("../../supabase/migrations/056_kora_school_sc012_grades_report_card.sql");
const api = ler("../../src/lib/apiNotas.js");
const ui = ler("../../src/NotasBoletim.jsx");
const semComentarios = (s) => s.replace(/--[^\n]*/g, "");

test("nota ausente nunca é exibida nem calculada como zero", () => {
  assert.equal(formatarNota(null), "—");
  assert.equal(formatarNota(undefined), "—");
  assert.equal(formatarNota(""), "—");
  assert.equal(formatarNota(7.375), "7,38");
  assert.equal(formatarNota(0), "0,00");
  assert.equal(mediaPrevia([]), null);
  assert.equal(mediaPrevia([{ nota: 7 }, { nota: 8.25 }]), 7.63);
  assert.equal(formatarFrequencia(null), "—");
  assert.equal(formatarFrequencia(66.67), "66,67%");
});

test("leitura de nota: 0 a 10, até duas casas, vírgula ou ponto", () => {
  assert.equal(lerNota("7,5"), 7.5);
  assert.equal(lerNota("10"), 10);
  assert.equal(lerNota("0"), 0);
  assert.equal(lerNota("10.5"), null);
  assert.equal(lerNota("7.333"), null);
  assert.equal(lerNota("-1"), null);
  assert.equal(lerNota(""), null);
  assert.equal(lerNota("abc"), null);
});

test("situações e resultados: nenhum rótulo de reprovação oficial automática", () => {
  for (const k of [...Object.keys(SITUACOES_DISCIPLINA), ...Object.keys(RESULTADOS)]) {
    assert.ok(migration.includes(`'${k}'`), `situação ausente na migration: ${k}`);
  }
  const textos = [...Object.values(SITUACOES_DISCIPLINA), ...Object.values(RESULTADOS)].join(" ").toLowerCase();
  assert.doesNotMatch(textos, /reprova/);
  assert.doesNotMatch(semComentarios(migration).toLowerCase(), /'reprovad/);
  assert.equal(rotuloSituacaoDisciplina("abaixo_da_media"), "Abaixo da média — aguarda análise");
  assert.equal(rotuloResultado("pendente_de_analise"), "Pendente de análise da escola");
});

test("toda mensagem mapeada existe literalmente na migration 056 (contrato)", () => {
  for (const chave of Object.keys(MENSAGENS)) assert.ok(migration.includes(`'${chave}'`), `mensagem ausente: ${chave}`);
  assert.equal(mensagemErroNotas({ code: "42501", message: "boletim nao disponivel" }), "Boletim não disponível.");
  assert.equal(mensagemErroNotas({ code: "42501", message: "permission denied for function lancar_nota" }), "Sem permissão para esta operação.");
  assert.match(mensagemErroNotas(new TypeError("Failed to fetch")), /conexão/);
});

test("decisões pedagógicas aprovadas estão no banco", () => {
  const m = semComentarios(migration);
  assert.match(m, /nota_minima_aprovacao numeric\(4,2\) NOT NULL DEFAULT 6\.00/);
  assert.match(m, /frequencia_minima numeric\(5,2\) NOT NULL DEFAULT 75\.00/);
  assert.match(m, /\bnota\s+numeric\(4,2\) NOT NULL/);
  assert.match(m, /round\(avg\(n\.nota\), 2\)/);
  assert.match(m, /regras de avaliacao congeladas apos o inicio do ano letivo/);
  assert.doesNotMatch(m, /coalesce\(\s*round\(avg/i);
});

test("API: lançamento envia só matrícula, disciplina, período, instrumento e nota", () => {
  const bloco = api.slice(api.indexOf("export async function lancarNota"), api.indexOf("export async function importarNotaAvaliacao"));
  for (const p of ["p_matricula_id", "p_disciplina_id", "p_periodo_letivo_id", "p_instrumento", "p_nota"]) assert.ok(bloco.includes(p));
  for (const proibido of ["tenant_id", "aluno_id", "turma_id", "ano_letivo_id", "lancado_por"]) assert.ok(!bloco.includes(proibido), proibido);
  assert.ok(!/\.from\("notas"\)\s*\.(insert|update|upsert|delete)/.test(api), "escrita direta em notas pelo cliente");
  assert.ok(!/\.from\("notas_correcoes"\)\s*\.(insert|update|delete)/.test(api));
  assert.ok(!/\.from\("fechamentos_periodo"\)/.test(api));
});

test("integração com avaliação online é explícita (sem importação automática)", () => {
  assert.ok(api.includes('supabase.rpc("importar_nota_avaliacao"'));
  assert.ok(ui.includes("onClick={importar}"));
  assert.doesNotMatch(semComentarios(migration), /CREATE TRIGGER[^;]*ON public\.avaliacao_tentativas/i);
});

test("UI: correção exige justificativa e fechamento pede confirmação", () => {
  assert.ok(ui.includes("corrigirNotaFechada({ notaId: corr.notaId, novaNota: valor, justificativa"));
  assert.ok(ui.includes("window.confirm("));
});
