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

// Linhas de public.teacher_assignment_roster(p_assignment_id) -> alunos da chamada.
// A RPC autoriza no banco (professor dono da atribuição ativa, mesmo tenant) e
// devolve vazio quando não autoriza. Aqui só se confere que toda linha é da
// turma e da disciplina da atribuição escolhida; divergência é erro, nunca lista.
export function alunosDaRoster(linhas, { turmaId, disciplinaId }) {
  const vistos = new Map();
  for (const l of linhas ?? []) {
    if (!l || !l.student_id) continue;
    if (String(l.class_id) !== String(turmaId) || String(l.subject_id) !== String(disciplinaId)) {
      const divergente = new Error("roster fora da turma/disciplina da atribuição");
      divergente.code = "KORA_ROSTER_DIVERGENTE";
      throw divergente;
    }
    if (!vistos.has(l.student_id)) {
      vistos.set(l.student_id, { id: l.student_id, nome: l.student_name ?? "", matriculaId: l.enrollment_id ?? null });
    }
  }
  return [...vistos.values()].sort((a, b) => a.nome.localeCompare(b.nome, "pt-BR"));
}

// Confirma que cada presença enviada voltou persistida (upsert ... select).
// Só há "Chamada salva" quando todas as enviadas foram gravadas.
export function conferirPresencasSalvas(enviadas, salvas) {
  const esperados = new Set((enviadas ?? []).map((p) => String(p.usuario_id)));
  const gravados = new Set((salvas ?? []).map((p) => String(p.usuario_id)));
  const faltando = [...esperados].filter((id) => !gravados.has(id));
  return { ok: esperados.size > 0 && faltando.length === 0, enviadas: esperados.size, gravadas: gravados.size, faltando };
}

// Erros da Chamada em mensagens para o professor/gestor.
export function mensagemErroChamada(erro) {
  const code = erro?.code;
  if (code === "42501") return "Sem permissão para esta turma e disciplina. Confirme com a gestão se a atribuição continua ativa.";
  if (code === "KORA_ATRIBUICAO_INATIVA") return "Sua atribuição a esta turma e disciplina foi revogada ou está inativa.";
  if (code === "KORA_ROSTER_DIVERGENTE") return "A lista de alunos recebida não corresponde à turma e disciplina escolhidas. Nada foi registrado.";
  if (code === "KORA_PRESENCAS_INCOMPLETAS") return "A chamada não foi salva por completo. Tente salvar novamente.";
  if (code === "23514") return "Os dados da aula não correspondem à turma, disciplina ou escola.";
  if (!code || erro?.name === "TypeError") return "Falha de conexão. Verifique a internet e tente novamente.";
  return "Não foi possível concluir a chamada. Tente novamente.";
}
