// KORA LEARN — SC-009 (cadastro de estudantes e matrícula oficial), PKG-2.
// Toda decisão é do banco (migration 055): RPCs SECURITY INVOKER com is_staff(),
// RLS existente e trigger de integridade (vagas sob trava, ano derivado da turma).
// O cliente nunca envia escola, curso, unidade nem ano letivo da matrícula.
import { supabase } from "./supabaseClient";

// Cria o estudante (perfil 'aluno', sem login) e emite o convite de uso único
// (24 h, modelo da 039). O token volta UMA vez.
export async function cadastrarEstudante({ nome, email, cpf, telefone, unidadeId }) {
  const { data, error } = await supabase.rpc("cadastrar_estudante", {
    p_nome: nome,
    p_email: email,
    p_cpf: cpf || null,
    p_telefone: telefone || null,
    p_unidade_id: unidadeId || null,
  });
  if (error) throw error;
  return data; // { aluno_id, convite }
}

// Matrícula oficial: escola, curso, unidade e ano letivo vêm da turma; situação ativa.
export async function matricularEstudante({ alunoId, turmaId }) {
  const { data, error } = await supabase.rpc("matricular_estudante", {
    p_aluno_id: alunoId,
    p_turma_id: turmaId,
  });
  if (error) throw error;
  return data;
}

// Matrículas ativas de um ano letivo (para ocupação e lista por turma). RLS matriculas_staff.
export async function matriculasAtivasDoAno(anoLetivoId) {
  const { data, error } = await supabase
    .from("matriculas")
    .select("id, turma_id, data_matricula, aluno:usuarios!matriculas_usuario_tenant_fk_sc003(id, nome, email, auth_user_id)")
    .eq("ano_letivo_id", anoLetivoId)
    .eq("situacao", "ativa")
    .order("data_matricula", { ascending: false });
  if (error) throw error;
  return data ?? [];
}

// Estudantes ativos da escola (RLS usuarios_select_staff).
export async function listarEstudantesAtivos() {
  const { data, error } = await supabase
    .from("usuarios")
    .select("id, nome, email, auth_user_id")
    .eq("perfil", "aluno")
    .eq("ativo", true)
    .order("nome", { ascending: true });
  if (error) throw error;
  return data ?? [];
}
