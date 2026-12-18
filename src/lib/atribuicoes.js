// Regras puras (sem Supabase) da interface de atribuições professor–turma–disciplina.
// A autorização real fica no banco (RPCs create/revoke_teacher_assignment,
// my_teacher_assignments e RLS); aqui só se adapta o formato para as telas.

// Linhas de public.my_teacher_assignments() -> uma opção por turma+disciplina atribuída.
export function opcoesDoProfessor(linhas) {
  return (linhas ?? [])
    .filter((l) => l && l.assignment_id && l.class_id && l.subject_id)
    .map((l) => ({
      opcaoId: String(l.assignment_id),
      atribuicaoId: l.assignment_id,
      id: l.class_id,
      turmaId: l.class_id,
      nome: l.class_name ?? "",
      turmaNome: l.class_name ?? "",
      disciplinaId: l.subject_id,
      disciplinaNome: l.subject_name ?? "",
      cursoId: l.course_id ?? null,
      cursoNome: l.course_name ?? "",
      unidadeNome: l.unit_name ?? "",
    }));
}

// Gestor/super_admin: turmas ativas com a 1ª disciplina do curso (comportamento
// anterior preservado), agora com uma chave de opção estável.
export function opcoesDoGestor(turmas) {
  return (turmas ?? []).filter(Boolean).map((t) => {
    const disciplinas = (t.curso?.disciplinas ?? [])
      .slice()
      .sort((a, b) => (a.ordem ?? 0) - (b.ordem ?? 0));
    const disciplina = disciplinas[0] ?? null;
    return {
      opcaoId: `${t.id}:${disciplina?.id ?? ""}`,
      atribuicaoId: null,
      id: t.id,
      turmaId: t.id,
      nome: t.nome ?? "",
      turmaNome: t.nome ?? "",
      disciplinaId: disciplina?.id ?? null,
      disciplinaNome: disciplina?.nome ?? "",
      cursoId: t.curso?.id ?? null,
      cursoNome: t.curso?.nome ?? "",
      unidadeNome: "",
    };
  });
}

export function rotuloOpcao(opcao) {
  if (!opcao) return "";
  return opcao.disciplinaNome ? `${opcao.nome} — ${opcao.disciplinaNome}` : opcao.nome;
}

// Erros de create/revoke_teacher_assignment e da RLS em mensagens para o gestor.
export function mensagemErroAtribuicao(erro) {
  const code = erro?.code;
  if (code === "42501") return "Sem permissão: só a gestão da escola pode criar ou revogar atribuições.";
  if (code === "23514") return "Professor, turma ou disciplina inválidos: verifique se estão ativos, se são desta escola e se a disciplina pertence ao curso da turma.";
  if (code === "23505") return "Essa atribuição já está ativa.";
  if (code === "KORA_NAO_REVOGADA") return "A atribuição não foi encontrada ou já estava revogada.";
  return "Não foi possível concluir a operação. Tente novamente.";
}
