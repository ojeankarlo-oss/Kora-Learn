// STAGING-SC004-01 — jornadas SC-004 pela API REAL do stack descartável
// (GoTrue signInWithPassword + PostgREST + Postgres local). Cada chamada é a mesma
// de src/lib/api.js (mesmas RPCs, mesmos selects/embeds, upsert ... select).
// Negações exigem SQLSTATE e mensagem exatos: um erro não relacionado não prova o controle.
// Executa UMA vez por stack provisionado (cria e revoga profA1 -> Turma A1 / Português A).
import { test } from "node:test";
import assert from "node:assert/strict";
import { M, as, anon, ids } from "../lib/harness.mjs";
import { runQuery } from "./api-queries.mjs";

const S = M.sc004;
const A = { tenant: ids.tenant("A"), turmaA1: ids.turma("A1"), turmaA2: ids.turma("A2"), turmaA3: S.turmas.A3.id,
  mat: ids.disciplina("A"), port: S.disciplinas.A_port.id, cursoA: ids.curso("A") };
const B = { tenant: ids.tenant("B"), turmaB1: ids.turma("B1"), mat: ids.disciplina("B") };
const U = { profA1: ids.user("profA1"), profA2: ids.user("profA2"), profB1: ids.user("profB1"), gestorA: ids.user("gestorA"),
  alunoA1: ids.user("alunoA1"), alunoA1b: ids.user("alunoA1b"), alunoB1: ids.user("alunoB1") };
const RLS_MSG = (t) => `new row violates row-level security policy for table "${t}"`;
const FORA_DO_TENANT = "assignment fora do tenant, curso, unidade ou estado ativo";

function denied(res, code, message, label) {
  assert.ok(res.error, `${label}: esperado erro ${code}, obtido sucesso (${JSON.stringify(res.data)?.slice(0, 200)})`);
  assert.equal(res.error.code, code, `${label}: SQLSTATE ${res.error.code} (${res.error.message})`);
  assert.equal(res.error.message, message, `${label}: mensagem inesperada`);
}
function okData(res, label) {
  assert.ifError(res.error ? new Error(`${label}: ${res.error.code} ${res.error.message}`) : null);
  return res.data;
}
const myPairs = (rows) => (rows ?? []).map((r) => `${r.class_name}/${r.subject_name}`).sort();
const rosterNames = (rows) => (rows ?? []).map((r) => r.student_name).sort();

// api.js: listarAtribuicoesProfessor (embed PostgREST com FK + RLS)
const listarAtribuicoes = (c) => c.from("atribuicoes_academicas_professor")
  .select("id, professor_id, turma_id, disciplina_id, created_at, professor:usuarios(id, nome), turma:turmas(id, nome), disciplina:disciplinas(id, nome)")
  .eq("ativo", true).order("created_at", { ascending: false });
const criar = (c, professorId, turmaId, disciplinaId) => c.rpc("create_teacher_assignment",
  { p_teacher_user_id: professorId, p_class_id: turmaId, p_subject_id: disciplinaId });
const revogar = (c, id) => c.rpc("revoke_teacher_assignment", { p_assignment_id: id });
const roster = (c, id) => c.rpc("teacher_assignment_roster", { p_assignment_id: id });
const registrar = (c, turmaId, disciplinaId, professorId, tenantId = A.tenant) => c.from("registros_aula")
  .insert({ tenant_id: tenantId, turma_id: turmaId, disciplina_id: disciplinaId, professor_id: professorId,
    data_aula: new Date().toISOString().slice(0, 10), tipo: "sincrona", ambiente: "STG SC004", observacao: null })
  .select().single();
const lancar = (c, registroId, alunos, tenantId = A.tenant) => c.from("presencas")
  .upsert(alunos.map((u) => ({ tenant_id: tenantId, registro_aula_id: registroId, usuario_id: u, situacao: "presente" })),
    { onConflict: "registro_aula_id,usuario_id" })
  .select("id, usuario_id");

const st = {};

test("J1 gestor A cria atribuição profA1 -> Turma A1 / Português A (só dados da Escola A nos seletores)", async () => {
  const g = await as("gestorA");
  const profs = okData(await g.from("usuarios").select("id, nome, email").eq("perfil", "professor").eq("ativo", true).order("nome"), "professores");
  assert.deepEqual(profs.map((p) => p.id).sort(), [U.profA1, U.profA2].sort(), "dropdown de professores só da Escola A");
  const turmas = okData(await g.from("turmas").select("id, nome, curso_id").eq("ativa", true).order("nome"), "turmas");
  assert.deepEqual(turmas.map((t) => t.id).sort(), [A.turmaA1, A.turmaA2, A.turmaA3].sort(), "dropdown de turmas só da Escola A");
  const discs = okData(await g.from("disciplinas").select("*").eq("curso_id", A.cursoA).order("ordem"), "disciplinas");
  assert.deepEqual(discs.map((d) => d.id).sort(), [A.mat, A.port].sort());
  const id = okData(await criar(g, U.profA1, A.turmaA1, A.port), "create_teacher_assignment");
  assert.match(String(id), /^[0-9a-f-]{36}$/);
  st.a1port = id;
  const lista = okData(await listarAtribuicoes(g), "listarAtribuicoesProfessor (embed)");
  const nova = lista.find((r) => r.id === id);
  assert.ok(nova, "nova atribuição listada");
  assert.equal(nova.professor?.nome, M.users.profA1.nome, "embed professor (FK + RLS)");
  assert.equal(nova.turma?.nome, M.turmas.A1.nome, "embed turma");
  assert.equal(nova.disciplina?.nome, S.disciplinas.A_port.nome, "embed disciplina");
  assert.ok(!lista.some((r) => r.id === S.atribuicoes.profB1_B1_mat.id), "nenhuma atribuição da Escola B");
});

test("J1b combinações inválidas recusadas pelo backend", async () => {
  const g = await as("gestorA");
  denied(await criar(g, U.profA1, A.turmaA1, A.port), "23505",
    'duplicate key value violates unique constraint "uq_atribuicoes_academicas_professor_active"', "duplicada");
  denied(await criar(g, U.alunoA1, A.turmaA1, A.mat), "23514", FORA_DO_TENANT, "aluno não é professor");
  denied(await criar(g, U.profA1, A.turmaA1, B.mat), "23514", FORA_DO_TENANT, "disciplina da Escola B");
  denied(await criar(g, U.profB1, A.turmaA1, A.mat), "23514", FORA_DO_TENANT, "professor da Escola B");
  const p = await as("profA1");
  denied(await criar(p, U.profA1, A.turmaA2, A.mat), "42501", "staff ativo requerido", "professor não cria");
  denied(await criar(anon(), U.profA1, A.turmaA2, A.mat), "42501", "permission denied for function create_teacher_assignment", "anon não cria");
});

test("J2 professor A1 vê só a atribuição canônica (vínculo legado não conta)", async () => {
  const p = await as("profA1");
  const my = okData(await p.rpc("my_teacher_assignments"), "my_teacher_assignments");
  assert.deepEqual(myPairs(my), [`${M.turmas.A1.nome}/${S.disciplinas.A_port.nome}`]);
  assert.equal(my[0].assignment_id, st.a1port);
});

test("J3 Chamada: professor obtém alunos pela roster; leitura direta de matrículas não libera", async () => {
  const p = await as("profA1");
  // Prova de RLS sem embed: o embed matriculas->usuarios de api.js é ambíguo no PostgREST
  // (PGRST201, FKs duplicadas desde a 040) e é cobrado como defeito de produto em J9.
  const direto = okData(await p.from("matriculas").select("id, usuario_id").eq("turma_id", A.turmaA1).eq("situacao", "ativa"), "matriculas");
  assert.equal(direto.length, 0, "RLS de matriculas não libera professor (por isso a UI usa a roster)");
  const r = okData(await roster(p, st.a1port), "teacher_assignment_roster");
  assert.deepEqual(rosterNames(r), [M.users.alunoA1.nome, M.users.alunoA1b.nome].sort());
  assert.ok(r.every((x) => x.class_id === A.turmaA1 && x.subject_id === A.port), "toda linha da turma/disciplina da atribuição");
});

test("J4 professor registra aula e presenças; só confirma o que voltou gravado", async () => {
  const p = await as("profA1");
  const reg = okData(await registrar(p, A.turmaA1, A.port, U.profA1), "criarRegistroAula");
  st.reg = reg.id;
  const salvas = okData(await lancar(p, reg.id, [U.alunoA1, U.alunoA1b]), "lancarPresencas");
  assert.deepEqual(salvas.map((x) => x.usuario_id).sort(), [U.alunoA1, U.alunoA1b].sort(), "upsert ... select devolve as 2 presenças");
  denied(await lancar(p, reg.id, [U.alunoB1]), "23514", "SC003_R18_ENROLLMENT_MISMATCH", "aluno da Escola B na chamada de A");
});

test("J5 materiais: publica na disciplina atribuída; outra disciplina negada", async () => {
  const p = await as("profA1");
  okData(await p.from("materiais_professor").insert({ tenant_id: A.tenant, turma_id: A.turmaA1, disciplina_id: A.port,
    professor_id: U.profA1, tipo: "link", titulo: "STG SC004 material", descricao: null, url: null }), "publicarMaterial");
  denied(await p.from("materiais_professor").insert({ tenant_id: A.tenant, turma_id: A.turmaA1, disciplina_id: A.mat,
    professor_id: U.profA1, tipo: "link", titulo: "STG SC004 negado", descricao: null, url: null }),
  "42501", RLS_MSG("materiais_professor"), "material em disciplina não atribuída");
});

test("J6 gestor revoga; acesso do professor termina (lista, roster, presença, aula)", async () => {
  const g = await as("gestorA");
  assert.equal(okData(await revogar(g, st.a1port), "revoke"), true);
  assert.equal(okData(await revogar(g, st.a1port), "revoke repetido"), false, "revogar de novo => false (UI: 'já revogada')");
  const lista = okData(await listarAtribuicoes(g), "lista após revogação");
  assert.ok(!lista.some((r) => r.id === st.a1port), "revogada sai da lista de ativas");
  const p = await as("profA1");
  assert.deepEqual(myPairs(okData(await p.rpc("my_teacher_assignments"), "my após revogação")), []);
  assert.deepEqual(okData(await roster(p, st.a1port), "roster após revogação"), []);
  denied(await lancar(p, st.reg, [U.alunoA1]), "42501", RLS_MSG("presencas"), "presença após revogação");
  denied(await registrar(p, A.turmaA1, A.port, U.profA1), "42501", RLS_MSG("registros_aula"), "nova aula após revogação");
});

test("J7 Agenda: professor não tem autorização canônica em avisos_turma (motivo da aba oculta)", async () => {
  const p = await as("profA2");
  denied(await p.from("avisos_turma").insert({ tenant_id: A.tenant, turma_id: A.turmaA2, professor_id: U.profA2,
    tipo: "aviso_geral", titulo: "STG SC004 aviso", descricao: null, data_evento: null }), "42501", RLS_MSG("avisos_turma"), "aviso do professor");
});

test("J8 Escola A x Escola B", async () => {
  const g = await as("gestorA");
  assert.equal(okData(await revogar(g, S.atribuicoes.profB1_B1_mat.id), "gestor A revoga B"), false);
  const pB = await as("profB1");
  assert.deepEqual(myPairs(okData(await pB.rpc("my_teacher_assignments"), "my profB1")), [`${M.turmas.B1.nome}/${M.disciplinas.B.nome}`]);
  assert.deepEqual(rosterNames(okData(await roster(pB, S.atribuicoes.profB1_B1_mat.id), "roster própria B")), [M.users.alunoB1.nome]);
  assert.deepEqual(okData(await roster(pB, S.atribuicoes.profA2_A2_mat.id), "roster de A por B"), []);
  denied(await registrar(pB, A.turmaA2, A.mat, U.profA2), "23514", "SC003_R15_COURSE_MISMATCH", "prof B registra aula em A");
  const pA2 = await as("profA2");
  assert.deepEqual(myPairs(okData(await pA2.rpc("my_teacher_assignments"), "my profA2")),
    [`${M.turmas.A2.nome}/${M.disciplinas.A.nome}`, `${S.turmas.A3.nome}/${M.disciplinas.A.nome}`].sort());
  assert.deepEqual(okData(await roster(pA2, S.atribuicoes.profB1_B1_mat.id), "roster de B por A2"), []);
  const gB = await as("gestorB");
  const listaB = okData(await listarAtribuicoes(gB), "lista gestor B");
  assert.deepEqual(listaB.map((r) => r.id), [S.atribuicoes.profB1_B1_mat.id], "gestor B só vê a atribuição da Escola B");
  assert.equal(okData(await revogar(gB, S.atribuicoes.profA2_A2_mat.id), "gestor B revoga A"), false);
});

test("J9 gestor na Chamada (limitação documentada: 1ª disciplina do curso)", async () => {
  const g = await as("gestorA");
  // Consultas reais de src/lib/api.js (STAGING-SC004-02: antes eram cópias literais).
  const turmas = okData(await runQuery(g, "minhasTurmasParaChamada").eq("ativa", true).order("nome"), "turmas do gestor");
  assert.deepEqual(turmas.map((t) => t.id).sort(), [A.turmaA1, A.turmaA2, A.turmaA3].sort());
  const alunos = okData(await runQuery(g, "alunosDaTurma").eq("turma_id", A.turmaA1).eq("situacao", "ativa"), "alunosDaTurma");
  assert.equal(alunos.length, 2);
  const reg = okData(await registrar(g, A.turmaA1, A.mat, U.gestorA), "gestor criarRegistroAula");
  const salvas = okData(await lancar(g, reg.id, [U.alunoA1, U.alunoA1b]), "gestor lancarPresencas");
  assert.equal(salvas.length, 2);
});

test("J10 turma sem alunos e chamadas sem sessão", async () => {
  const pA2 = await as("profA2");
  assert.deepEqual(okData(await roster(pA2, S.atribuicoes.profA2_A3_mat.id), "roster A3"), [], "turma sem alunos => lista vazia");
  const my = okData(await pA2.rpc("my_teacher_assignments"), "my profA2");
  assert.ok(my.some((r) => r.assignment_id === S.atribuicoes.profA2_A3_mat.id), "atribuição ativa => UI mostra 'nenhum aluno', não 'revogada'");
  denied(await roster(anon(), S.atribuicoes.profA2_A2_mat.id), "42501", "permission denied for function teacher_assignment_roster", "anon roster");
});
