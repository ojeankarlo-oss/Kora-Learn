// Issue #13 — regras puras da UI de atribuições (src/lib/atribuicoes.js).
// A autorização real é testada no PostgreSQL descartável
// (tests/school/sql/sc004_ui_assignment_flow_qa.sql).
import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import {
  opcoesDoProfessor, opcoesDoGestor, rotuloOpcao, mensagemErroAtribuicao,
  alunosDaRoster, conferirPresencasSalvas, mensagemErroChamada,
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
  assert.equal((api.match(/rpc\("my_teacher_assignments"\)/g) || []).length, 3, "Chamada, ProfessorApp e atribuicaoAtiva");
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

// ---- Corrective patch: Chamada via teacher_assignment_roster ----
const ctx = { turmaId: "t1", disciplinaId: "d1" };
const aluno = (over = {}) => ({ student_id: "s1", student_name: "Bia", student_email: "b@x.invalid",
  enrollment_id: "m1", class_id: "t1", subject_id: "d1", ...over });

test("roster: alunos da atribuição, ordenados e sem duplicata", () => {
  const lista = alunosDaRoster([aluno({ student_id: "s2", student_name: "Ana", enrollment_id: "m2" }), aluno(), aluno()], ctx);
  assert.deepEqual(lista.map((a) => [a.id, a.nome, a.matriculaId]), [["s2", "Ana", "m2"], ["s1", "Bia", "m1"]]);
});

test("roster vazio (sem alunos, sem atribuição ou outra escola) não vira lista", () => {
  assert.deepEqual(alunosDaRoster([], ctx), []);
  assert.deepEqual(alunosDaRoster(null, ctx), []);
});

test("roster de outra turma ou disciplina é erro, nunca lista", () => {
  assert.throws(() => alunosDaRoster([aluno({ class_id: "t2" })], ctx), { code: "KORA_ROSTER_DIVERGENTE" });
  assert.throws(() => alunosDaRoster([aluno(), aluno({ student_id: "s9", subject_id: "d2" })], ctx), { code: "KORA_ROSTER_DIVERGENTE" });
});

test("presenças: só confirma quando todas as enviadas voltaram gravadas", () => {
  const enviadas = [{ usuario_id: "s1" }, { usuario_id: "s2" }];
  assert.deepEqual(conferirPresencasSalvas(enviadas, [{ id: "p1", usuario_id: "s1" }, { id: "p2", usuario_id: "s2" }]),
    { ok: true, enviadas: 2, gravadas: 2, faltando: [] });
  const parcial = conferirPresencasSalvas(enviadas, [{ id: "p1", usuario_id: "s1" }]);
  assert.equal(parcial.ok, false);
  assert.deepEqual(parcial.faltando, ["s2"]);
  assert.equal(conferirPresencasSalvas(enviadas, []).ok, false);
  assert.equal(conferirPresencasSalvas(enviadas, null).ok, false);
  assert.equal(conferirPresencasSalvas([], []).ok, false, "chamada vazia nunca é 'salva'");
});

test("mensagens da Chamada por SQLSTATE e códigos locais", () => {
  assert.match(mensagemErroChamada({ code: "42501" }), /Sem permissão/);
  assert.match(mensagemErroChamada({ code: "KORA_ATRIBUICAO_INATIVA" }), /revogada/);
  assert.match(mensagemErroChamada({ code: "KORA_ROSTER_DIVERGENTE" }), /Nada foi registrado/);
  assert.match(mensagemErroChamada({ code: "KORA_PRESENCAS_INCOMPLETAS" }), /não foi salva por completo/);
  assert.match(mensagemErroChamada({ code: "23514" }), /não correspondem/);
  assert.match(mensagemErroChamada(new TypeError("Failed to fetch")), /Falha de conexão/);
  assert.match(mensagemErroChamada({ code: "PGRST301" }), /Tente novamente/);
});

test("api: roster pela RPC canônica e presenças conferidas após upsert ... select", () => {
  const api = fs.readFileSync("src/lib/api.js", "utf8");
  assert.match(api, /rpc\("teacher_assignment_roster", \{ p_assignment_id: atribuicaoId \}\)/);
  const migration = fs.readFileSync("supabase/migrations/042_kora_school_canonical_assignment_integrity.sql", "utf8");
  assert.match(migration, /FUNCTION public\.teacher_assignment_roster\(p_assignment_id uuid\)/);
  assert.match(api, /\.upsert\(registros, \{ onConflict: "registro_aula_id,usuario_id" \}\)\s*\.select\("id, usuario_id"\)/);
  assert.match(api, /conferirPresencasSalvas\(registros, data\)[\s\S]{0,120}if \(!conferencia\.ok\)/);
  assert.match(api, /code = "KORA_PRESENCAS_INCOMPLETAS"/);
  assert.match(api, /code = "KORA_ATRIBUICAO_INATIVA"/);
});

test("Chamada: professor usa a roster, alunos antes do registro, sucesso só após conferência", () => {
  const tela = fs.readFileSync("src/Chamada.jsx", "utf8");
  const inicio = tela.slice(tela.indexOf("const iniciarChamada"), tela.indexOf("const marcarTodosPresentes"));
  assert.match(inicio, /turmaSelecionada\?\.atribuicaoId\s*\?\s*await alunosDaAtribuicao\(/);
  assert(inicio.indexOf("alunosDaAtribuicao(") < inicio.indexOf("criarRegistroAula("), "lista antes do registro");
  assert(inicio.indexOf("if (lista.length === 0)") < inicio.indexOf("criarRegistroAula("), "sem aula vazia");
  const salvar = tela.slice(tela.indexOf("const salvarChamada"), tela.indexOf("const box ="));
  assert.match(salvar, /if \(!registroAtual \|\| !\(alunos \|\| \[\]\)\.length\) return;/);
  assert(salvar.indexOf("await lancarPresencas(") < salvar.indexOf("Chamada salva"), "sucesso só depois do retorno");
  assert.doesNotMatch(salvar, /toast\?\.\("Chamada salva ✓"\)/);
});

test("Agenda oculta para professor, sem chamadas a avisos_turma pela tela", () => {
  const app = fs.readFileSync("src/ProfessorApp.jsx", "utf8");
  assert.match(app, /export const AGENDA_PROFESSOR_HABILITADA = false;/);
  assert.match(app, /\.filter\(\(a\) => a\.id !== "avisos" \|\| AGENDA_PROFESSOR_HABILITADA\)/);
  assert.match(app, /\{aba === "avisos" && AGENDA_PROFESSOR_HABILITADA && \(/);
  const roteador = fs.readFileSync("src/App.jsx", "utf8");
  assert.match(roteador, /perfil\.perfil === "professor"\s*\?\s*<ProfessorApp/);
  const outros = fs.readdirSync("src").filter((f) => f.endsWith(".jsx") && f !== "ProfessorApp.jsx")
    .filter((f) => /AvisosTurma|criarAvisoTurma|avisosDaTurma/.test(fs.readFileSync(`src/${f}`, "utf8")));
  assert.deepEqual(outros, [], "nenhuma outra tela usa a Agenda do professor");
});
