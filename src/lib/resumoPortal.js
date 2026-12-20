// Regras puras do portal do responsável (SC-008, PKG-1): agrupamento por aluno
// de frequência (view frequencia_consolidada) e notas (avaliacao_tentativas).
// Sem Supabase: testável em Node e reaproveitado por src/lib/apiResponsaveis.js.
export function resumoPorAluno(alunos, frequencias, tentativas, nomes = { turmas: {}, disciplinas: {} }) {
  return (alunos ?? []).map((a) => {
    const alunoId = a.aluno_id;
    const nome = a.alunos?.nome ?? "Aluno";
    const freq = (frequencias ?? []).filter((f) => f.usuario_id === alunoId);
    const notas = (tentativas ?? [])
      .filter((t) => t.usuario_id === alunoId && t.nota != null)
      .map((t) => ({ ...t, nota: Number(t.nota), nota_maxima: t.nota_maxima == null ? null : Number(t.nota_maxima) }));
    const totalAulas = freq.reduce((s, f) => s + Number(f.total_aulas || 0), 0);
    const totalPresencas = freq.reduce((s, f) => s + Number(f.total_presencas || 0) + Number(f.total_justificadas || 0), 0);
    return {
      id: alunoId,
      nome,
      parentesco: a.parentesco,
      autorizadoRetirar: !!a.autorizado_retirar,
      frequencia: freq.map((f) => ({
        turma: nomes.turmas?.[f.turma_id] ?? "Turma",
        disciplina: nomes.disciplinas?.[f.disciplina_id] ?? "Disciplina",
        percentual: f.percentual_frequencia == null ? null : Number(f.percentual_frequencia),
        totalAulas: Number(f.total_aulas || 0),
      })),
      frequenciaGeral: totalAulas === 0 ? null : Math.round((1000 * totalPresencas) / totalAulas) / 10,
      notas,
    };
  });
}
