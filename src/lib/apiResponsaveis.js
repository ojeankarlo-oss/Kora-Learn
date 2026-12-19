// KORA LEARN — SC-008 (responsáveis), PKG-1. Camada de dados em módulo próprio
// para não conflitar com src/lib/api.js. Toda decisão de acesso é do banco
// (migration 054): RPCs SECURITY INVOKER com is_staff(), RLS e helpers
// responsavel_vinculado / responsavel_na_turma. O tenant nunca é enviado pelo
// cliente.
import { supabase } from "./supabaseClient";

/* ---------------- GESTÃO ---------------- */

// Cria o responsável (perfil 'responsavel', sem login) e emite o convite de uso
// único (24 h). O token volta UMA vez: a gestão o entrega ao responsável.
export async function criarResponsavel({ nome, email, cpf, telefone, unidadeId }) {
  const { data, error } = await supabase.rpc("criar_responsavel", {
    p_nome: nome,
    p_email: email,
    p_cpf: cpf || null,
    p_telefone: telefone || null,
    p_unidade_id: unidadeId || null,
  });
  if (error) throw error;
  return data; // { responsavel_id, convite }
}

// Reemite o convite (invalida o anterior). Usuário da própria escola, ainda sem login.
export async function reemitirConvite(usuarioId) {
  const { data, error } = await supabase.rpc("criar_convite_vinculo", { p_usuario_id: usuarioId });
  if (error) throw error;
  return data;
}

// Responsáveis da escola visível à gestão (RLS usuarios_select_staff).
export async function listarResponsaveis() {
  const { data, error } = await supabase
    .from("usuarios")
    .select("id, nome, email, telefone, ativo, auth_user_id, unidade_id")
    .eq("perfil", "responsavel")
    .order("nome", { ascending: true });
  if (error) throw error;
  return data ?? [];
}

// Alunos da escola visível à gestão (RLS usuarios_select_staff).
export async function listarAlunosDaEscola() {
  const { data, error } = await supabase
    .from("usuarios")
    .select("id, nome, ativo")
    .eq("perfil", "aluno")
    .order("nome", { ascending: true });
  if (error) throw error;
  return data ?? [];
}

// Vínculos da escola (inclui revogados: histórico). RLS vinculos_staff_select.
export async function listarVinculos() {
  const { data, error } = await supabase
    .from("vinculos_responsavel_aluno")
    .select("id, responsavel_id, aluno_id, parentesco, principal, autorizado_retirar, ativo, criado_por, revogado_por, revogado_em, revogado_motivo, created_at, updated_at")
    .order("created_at", { ascending: false });
  if (error) throw error;
  return data ?? [];
}

export async function criarVinculo({ responsavelId, alunoId, parentesco, principal, autorizadoRetirar }) {
  const { data, error } = await supabase.rpc("criar_vinculo_responsavel", {
    p_responsavel_id: responsavelId,
    p_aluno_id: alunoId,
    p_parentesco: parentesco,
    p_principal: !!principal,
    p_autorizado_retirar: !!autorizadoRetirar,
  });
  if (error) throw error;
  return data;
}

export async function atualizarVinculo({ vinculoId, parentesco, principal, autorizadoRetirar }) {
  const { data, error } = await supabase.rpc("atualizar_vinculo_responsavel", {
    p_vinculo_id: vinculoId,
    p_parentesco: parentesco,
    p_principal: !!principal,
    p_autorizado_retirar: !!autorizadoRetirar,
  });
  if (error) throw error;
  return data;
}

export async function revogarVinculo(vinculoId, motivo) {
  const { data, error } = await supabase.rpc("revogar_vinculo_responsavel", {
    p_vinculo_id: vinculoId,
    p_motivo: motivo,
  });
  if (error) throw error;
  return data;
}

/* ---------------- PORTAL DO RESPONSÁVEL ---------------- */

// Alunos vinculados (ativos) ao responsável logado. O filtro no cliente é só
// conforto: o RLS (usuarios_responsavel_select) devolve apenas os vinculados.
export async function meusAlunosVinculados() {
  const { data, error } = await supabase
    .from("vinculos_responsavel_aluno")
    .select("aluno_id, parentesco, autorizado_retirar, alunos:usuarios!vinculos_aluno_tenant_fk_sc008(id, nome)")
    .eq("ativo", true);
  if (error) throw error;
  return data ?? [];
}

// Frequência consolidada (view security_invoker sobre presencas × registros_aula).
export async function frequenciaDosVinculados() {
  const { data, error } = await supabase
    .from("frequencia_consolidada")
    .select("usuario_id, turma_id, disciplina_id, total_presencas, total_ausencias, total_justificadas, total_aulas, percentual_frequencia")
    .order("usuario_id", { ascending: true });
  if (error) throw error;
  return data ?? [];
}

// Matrículas dos vinculados (RLS matriculas_responsavel_select).
export async function matriculasDosVinculados() {
  const { data, error } = await supabase
    .from("matriculas")
    .select("usuario_id, turma_id, situacao, turmas:turma_id(id, nome), cursos:curso_id(nome)")
    .order("usuario_id", { ascending: true });
  if (error) throw error;
  return data ?? [];
}

// Avaliações corrigidas dos vinculados (RLS avaliacao_tentativas_responsavel_select).
export async function tentativasDosVinculados() {
  const { data, error } = await supabase
    .from("avaliacao_tentativas")
    .select("usuario_id, avaliacao_id, numero_tentativa, nota, nota_maxima, percentual, aprovada, situacao, enviada_em")
    .in("situacao", ["enviada", "corrigida"])
    .order("enviada_em", { ascending: false });
  if (error) throw error;
  return data ?? [];
}

// Nomes de turmas/disciplinas para exibir (visíveis a toda a escola).
export async function nomesDeTurmasEDisciplinas() {
  const [turmas, disciplinas] = await Promise.all([
    supabase.from("turmas").select("id, nome"),
    supabase.from("disciplinas").select("id, nome"),
  ]);
  if (turmas.error) throw turmas.error;
  if (disciplinas.error) throw disciplinas.error;
  return {
    turmas: Object.fromEntries((turmas.data ?? []).map((t) => [t.id, t.nome])),
    disciplinas: Object.fromEntries((disciplinas.data ?? []).map((d) => [d.id, d.nome])),
  };
}

export { resumoPorAluno } from "./resumoPortal";
