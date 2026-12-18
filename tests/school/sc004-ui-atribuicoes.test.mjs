// Issue #13 — regras puras da UI de atribuições (src/lib/atribuicoes.js).
// A autorização real é testada no PostgreSQL descartável
// (tests/school/sql/sc004_ui_assignment_flow_qa.sql).
import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import {
  opcoesDoProfessor, opcoesDoGestor, rotuloOpcao, mensagemErroAtribuicao,
} from "../../src/lib/atribuicoes.js";

const linha = (over = {}) => ({
  assignment_id: "a1", class_id: "t1", class_name: "7A", subject_id: "d1", subject_name: "Matemática",
  course_id: "c1", course_name: "Fundamental II", unit_id: "u1", unit_name: "Sede", ...over,
});

test("professor: uma opção por atribuição, com a disciplina atribuída", () => {
  const opcoes = opcoesDoProfessor([
    linha(),
    linha({ assignment_id: "a2", subject_id: "d2", subject_name: "Física" }),
  ]);
  assert.equal(opcoes.length, 2);
  assert.deepEqual(opcoes.map((o) => [o.opcaoId, o.turmaId, o.disciplinaId]), [["a1", "t1", "d1"], ["a2", "t1", "d2"]]);
  assert.equal(new Set(opcoes.map((o) => o.opcaoId)).size, 2, "mesma turma com 2 disciplinas não colide");
  assert.equal(opcoes[0].id, "t1");
  assert.equal(opcoes[0].nome, "7A");
  assert.equal(opcoes[0].turmaNome, "7A");
  assert.equal(opcoes[0].cursoId, "c1");
  assert.equal(opcoes[1].disciplinaNome, "Física");
});

test("professor sem atribuição: lista vazia", () => {
  assert.deepEqual(opcoesDoProfessor([]), []);
  assert.deepEqual(opcoesDoProfessor(null), []);
});

test("professor: linhas incompletas são descartadas (nunca disciplina inventada)", () => {
  const opcoes = opcoesDoProfessor([linha({ subject_id: null }), linha({ class_id: null }), linha({ assignment_id: null }), null]);
  assert.deepEqual(opcoes, []);
});

test("gestor: comportamento anterior preservado (1ª disciplina por ordem)", () => {
  const opcoes = opcoesDoGestor([
    { id: "t1", nome: "7A", curso: { id: "c1", nome: "F2", disciplinas: [
      { id: "d2", nome: "Física", ordem: 2 }, { id: "d1", nome: "Matemática", ordem: 1 },
    ] } },
    { id: "t2", nome: "8A", curso: { id: "c1", nome: "F2", disciplinas: [] } },
  ]);
  assert.deepEqual(opcoes.map((o) => [o.opcaoId, o.turmaId, o.disciplinaId]), [["t1:d1", "t1", "d1"], ["t2:", "t2", null]]);
  assert.equal(opcoes[0].atribuicaoId, null);
});

test("rótulo mostra turma e disciplina", () => {
  assert.equal(rotuloOpcao({ nome: "7A", disciplinaNome: "Matemática" }), "7A — Matemática");
  assert.equal(rotuloOpcao({ nome: "8A", disciplinaNome: "" }), "8A");
  assert.equal(rotuloOpcao(null), "");
});

test("mensagens por SQLSTATE das RPCs e da RLS", () => {
  assert.match(mensagemErroAtribuicao({ code: "42501" }), /Sem permissão/);
  assert.match(mensagemErroAtribuicao({ code: "23514" }), /desta escola/);
  assert.match(mensagemErroAtribuicao({ code: "23505" }), /já está ativa/);
  assert.match(mensagemErroAtribuicao({ code: "KORA_NAO_REVOGADA" }), /já estava revogada/);
  assert.match(mensagemErroAtribuicao({ code: "XX000" }), /Tente novamente/);
  assert.match(mensagemErroAtribuicao(undefined), /Tente novamente/);
});

test("src/ não usa mais professores_turmas nem a RPC legada", () => {
  const arquivos = [];
  const andar = (dir) => {
    for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
      const p = `${dir}/${e.name}`;
      if (e.isDirectory()) andar(p);
      else if (/\.(js|jsx|ts|tsx)$/.test(e.name)) arquivos.push(p);
    }
  };
  andar("src");
  const ofensores = arquivos.filter((p) => /professores_turmas|minhas_turmas_professor/.test(fs.readFileSync(p, "utf8")));
  assert.deepEqual(ofensores, []);
});

test("api.js usa as RPCs canônicas com os nomes de parâmetro do banco", () => {
  const api = fs.readFileSync("src/lib/api.js", "utf8");
  assert.match(api, /rpc\("create_teacher_assignment", \{\s*p_teacher_user_id: professorId,\s*p_class_id: turmaId,\s*p_subject_id: disciplinaId,\s*\}\)/);
  assert.match(api, /rpc\("revoke_teacher_assignment", \{\s*p_assignment_id: atribuicaoId,\s*\}\)/);
  assert.equal((api.match(/rpc\("my_teacher_assignments"\)/g) || []).length, 2);
  assert.doesNotMatch(api, /from\("atribuicoes_academicas_professor"\)\s*\.(insert|update|delete|upsert)/);
  const migration = fs.readFileSync("supabase/migrations/042_kora_school_canonical_assignment_integrity.sql", "utf8");
  assert.match(migration, /FUNCTION public\.create_teacher_assignment\(\s*p_teacher_user_id uuid,\s*p_class_id uuid,\s*p_subject_id uuid\s*\)/);
  assert.match(migration, /FUNCTION public\.revoke_teacher_assignment\(p_assignment_id uuid\)/);
});

test("tela de vínculos: disciplina obrigatória, revogação e sem atalho 'me vincular'", () => {
  const tela = fs.readFileSync("src/VinculosProfessorTurma.jsx", "utf8");
  assert.match(tela, /if \(!professorId \|\| !turmaId \|\| !disciplinaId\)/);
  assert.match(tela, /listarDisciplinasDoCurso\(turma\.curso_id\)/);
  assert.match(tela, /revogarAtribuicaoProfessor\(a\.id\)/);
  assert.doesNotMatch(tela, /meVincular|perfil\?\.id/);
});
