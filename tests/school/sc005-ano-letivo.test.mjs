// PR-PILOT-01 — regras puras da tela de ano letivo, períodos e turmas
// (src/lib/anoLetivo.js). A autorização real é testada no PostgreSQL descartável
// (tests/school/sql/sc005_pr_pilot_01_qa.sql).
import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import {
  OFERTAS, rotuloOferta, podeCorrigir,
  REGIMES, regimeInfo, rotuloSituacao, proximaSituacao, proximaOrdem, nomeSugeridoPeriodo,
  formatarData, validarAnoLetivo, validarPeriodo, validarTurma, mensagemErroAnoLetivo,
} from "../../src/lib/anoLetivo.js";

const migration = fs.readFileSync(new URL("../../supabase/migrations/053_kora_school_sc005_academic_year_classes.sql", import.meta.url), "utf8");

test("regimes espelham os limites do banco (sem modalidade universal)", () => {
  assert.deepEqual(REGIMES.map((r) => [r.id, r.max]), [["bimestral", 4], ["trimestral", 3], ["semestral", 2], ["personalizado", 12]]);
  assert.ok(migration.includes("CASE v_ano.regime WHEN 'bimestral' THEN 4 WHEN 'trimestral' THEN 3 WHEN 'semestral' THEN 2 ELSE 12 END"));
  assert.ok(migration.includes("regime IN ('bimestral', 'trimestral', 'semestral', 'personalizado')"));
  assert.equal(regimeInfo("mensal"), null);
});

test("ofertas espelham o CHECK da 053 (calendários simultâneos por oferta)", () => {
  const ids = OFERTAS.map((o) => o.id);
  assert.deepEqual(ids, ["regular", "eja", "tecnico", "contraturno", "livre", "graduacao", "pos"]);
  const lista = ids.map((i) => `'${i}'`).join(", ");
  assert.ok(migration.includes(`CHECK (oferta IN (${lista}))`), "CHECK da tabela");
  assert.equal(migration.split(`p_oferta NOT IN (${lista})`).length, 3, "validação nas RPCs criar/corrigir");
  assert.ok(migration.includes("a.tenant_id = NEW.tenant_id AND a.oferta = NEW.oferta AND a.id <> NEW.id"), "sobreposição por escola e oferta");
  assert.ok(migration.includes("'kora.sc005.ano:' || NEW.tenant_id::text || ':' || NEW.oferta"), "lock por escola e oferta");
  assert.equal(rotuloOferta("eja"), "EJA");
});

test("correção só em planejamento", () => {
  assert.equal(podeCorrigir({ situacao: "planejamento" }), true);
  assert.equal(podeCorrigir({ situacao: "em_andamento" }), false);
  assert.equal(podeCorrigir({ situacao: "encerrado" }), false);
  assert.equal(podeCorrigir(null), false);
});

test("situação só avança e encerrado é final", () => {
  assert.equal(proximaSituacao("planejamento"), "em_andamento");
  assert.equal(proximaSituacao("em_andamento"), "encerrado");
  assert.equal(proximaSituacao("encerrado"), null);
  assert.equal(rotuloSituacao("encerrado"), "Encerrado");
});

test("próxima ordem: menor livre dentro do regime; null quando completo", () => {
  assert.equal(proximaOrdem([], "bimestral"), 1);
  assert.equal(proximaOrdem([{ ordem: 1 }, { ordem: 2 }, { ordem: 4 }], "bimestral"), 3);
  assert.equal(proximaOrdem([{ ordem: 1 }, { ordem: 2 }], "semestral"), null);
  assert.equal(proximaOrdem([], "desconhecido"), null);
  assert.equal(nomeSugeridoPeriodo(3, "bimestral"), "3º bimestre");
  assert.equal(nomeSugeridoPeriodo(2, "trimestral"), "2º trimestre");
});

test("datas: formato local sem fuso", () => {
  assert.equal(formatarData("2027-02-01"), "01/02/2027");
  assert.equal(formatarData(""), "");
});

test("pré-validação orienta, mas não substitui o banco", () => {
  assert.equal(validarAnoLetivo({ nome: "2027", dataInicio: "2027-02-01", dataFim: "2027-12-15", regime: "bimestral", oferta: "regular" }), null);
  assert.match(validarAnoLetivo({ nome: "2027", dataInicio: "2027-02-01", dataFim: "2027-12-15", regime: "bimestral", oferta: "EJA" }), /oferta/);
  assert.match(validarAnoLetivo({ nome: " ", dataInicio: "2027-02-01", dataFim: "2027-12-15", regime: "bimestral" }), /nome/);
  assert.match(validarAnoLetivo({ nome: "x", dataInicio: "2027-12-15", dataFim: "2027-02-01", regime: "bimestral" }), /depois/);
  const ano = { data_inicio: "2027-02-01", data_fim: "2027-12-15" };
  assert.equal(validarPeriodo({ ordem: 1, nome: "1º bimestre", dataInicio: "2027-02-01", dataFim: "2027-04-15" }, ano), null);
  assert.match(validarPeriodo({ ordem: 1, nome: "x", dataInicio: "2027-01-01", dataFim: "2027-04-15" }, ano), /dentro/);
  assert.match(validarPeriodo({ ordem: null, nome: "x", dataInicio: "2027-02-01", dataFim: "2027-04-15" }, ano), /todos os períodos/);
  assert.equal(validarTurma({ nome: "6º Ano A", cursoId: "c", unidadeId: "u", maxAlunos: "" }), null);
  assert.match(validarTurma({ nome: "6º Ano A", cursoId: "c", unidadeId: "", maxAlunos: "" }), /unidade/);
  assert.match(validarTurma({ nome: "6º Ano A", cursoId: "c", unidadeId: "u", maxAlunos: "0" }), /capacidade/);
});

test("toda mensagem mapeada existe literalmente na migration 053 (contrato)", () => {
  const src = fs.readFileSync(new URL("../../src/lib/anoLetivo.js", import.meta.url), "utf8");
  const chaves = [...src.matchAll(/^ {2}"([^"]+)": "/gm)].map((m) => m[1]);
  assert.ok(chaves.length >= 20, `chaves mapeadas: ${chaves.length}`);
  for (const chave of chaves) assert.ok(migration.includes(`'${chave}'`), `mensagem ausente na 053: ${chave}`);
  assert.ok(migration.includes("'ordem do periodo excede o regime % do ano letivo'"));
});

test("erros: mensagem exata vira texto; desconhecido cai no genérico pelo código", () => {
  assert.equal(mensagemErroAnoLetivo({ code: "42501", message: "gestao ativa da escola requerida" }),
    "Sem permissão: só a gestão da escola pode configurar o ano letivo e criar turmas.");
  assert.equal(mensagemErroAnoLetivo({ code: "23505", message: "ja existe turma com este nome neste ano letivo, curso e unidade" }),
    "Já existe uma turma com esse nome neste ano letivo, curso e unidade.");
  assert.equal(mensagemErroAnoLetivo({ code: "23514", message: "ordem do periodo excede o regime semestral do ano letivo" }),
    "Este ano letivo já tem todos os períodos permitidos pelo regime.");
  assert.equal(mensagemErroAnoLetivo({ code: "42501", message: "permission denied for function criar_turma" }), "Sem permissão para esta operação.");
  assert.equal(mensagemErroAnoLetivo({ code: "XX000", message: "?" }), "Não foi possível concluir a operação. Tente novamente.");
  assert.match(mensagemErroAnoLetivo(new TypeError("Failed to fetch")), /conexão/);
});

test("criar turma pela API não toca em atribuições (SC-004 segue canônico)", () => {
  const api = fs.readFileSync(new URL("../../src/lib/api.js", import.meta.url), "utf8");
  const inicio = api.indexOf("export async function criarTurma(");
  const fim = api.indexOf("\n}\n", inicio);
  const corpo = api.slice(inicio, fim);
  assert.ok(corpo.includes('supabase.rpc("criar_turma"'));
  assert.ok(!/atribuic|professor|tenant_id/i.test(corpo), "criarTurma não envia tenant nem cria atribuição");
  const fn = migration.slice(migration.indexOf("CREATE OR REPLACE FUNCTION public.criar_turma("), migration.indexOf("REVOKE ALL ON FUNCTION public.criar_ano_letivo"));
  assert.ok(!/atribuicoes_academicas_professor|professores_turmas/.test(fn.replace(/--[^\n]*/g, "")), "criar_turma não escreve atribuições");
  assert.ok(/SECURITY INVOKER/.test(fn) && !/SECURITY DEFINER/.test(fn));
});

test("correções: RPCs INVOKER, sem DELETE e só colunas configuráveis no UPDATE", () => {
  const api = fs.readFileSync(new URL("../../src/lib/api.js", import.meta.url), "utf8");
  assert.ok(api.includes('supabase.rpc("corrigir_ano_letivo"') && api.includes('supabase.rpc("corrigir_periodo_letivo"'));
  for (const nome of ["corrigir_ano_letivo", "corrigir_periodo_letivo"]) {
    const i = migration.indexOf(`CREATE OR REPLACE FUNCTION public.${nome}(`);
    const corpo = migration.slice(i, migration.indexOf("$$;", i));
    assert.ok(/SECURITY INVOKER/.test(corpo) && !/SECURITY DEFINER/.test(corpo), nome);
    assert.ok(corpo.includes("gestao ativa da escola requerida"), nome);
  }
  assert.ok(migration.includes("GRANT UPDATE (situacao, nome, data_inicio, data_fim, regime, oferta) ON TABLE public.anos_letivos TO authenticated;"));
  assert.ok(migration.includes("GRANT UPDATE (nome, data_inicio, data_fim) ON TABLE public.periodos_letivos TO authenticated;"));
  assert.ok(!/GRANT[^;]*DELETE/i.test(migration.replace(/--[^\n]*/g, "")), "nenhum DELETE concedido");
});
