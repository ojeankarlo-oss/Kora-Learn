// KORA LEARN — SC-012 (notas, médias e boletim), PKG-3. Toda decisão é do banco
// (migration 056): professor só com atribuição canônica ativa (SC-004), período aberto
// e ano em andamento; fechamento e correção só pela gestão; boletim com autorização
// explícita (gestão, o próprio aluno, responsável vinculado e elegível). O cliente
// nunca envia escola, aluno, turma nem ano letivo da nota.
import { supabase } from "./supabaseClient";

export async function configurarRegrasAvaliacao({ anoLetivoId, notaMinima, frequenciaMinima, exigeFrequencia }) {
  const { data, error } = await supabase.rpc("configurar_regras_avaliacao", {
    p_ano_letivo_id: anoLetivoId, p_nota_minima: Number(notaMinima),
    p_frequencia_minima: Number(frequenciaMinima), p_exige_frequencia: !!exigeFrequencia,
  });
  if (error) throw error;
  return data === true;
}

export async function regrasDoAno(anoLetivoId) {
  const { data, error } = await supabase
    .from("anos_letivos")
    .select("id, nome, situacao, nota_minima_aprovacao, frequencia_minima, exige_frequencia")
    .eq("id", anoLetivoId)
    .maybeSingle();
  if (error) throw error;
  return data;
}

// Períodos da turma com indicação de fechamento (professor atribuído ou gestão).
export async function periodosDaTurma(turmaId) {
  const { data, error } = await supabase.rpc("periodos_da_turma", { p_turma_id: turmaId });
  if (error) throw error;
  return data ?? [];
}

export async function lancarNota({ matriculaId, disciplinaId, periodoId, instrumento, nota }) {
  const { data, error } = await supabase.rpc("lancar_nota", {
    p_matricula_id: matriculaId, p_disciplina_id: disciplinaId, p_periodo_letivo_id: periodoId,
    p_instrumento: instrumento, p_nota: Number(nota),
  });
  if (error) throw error;
  return data;
}

// Integração explícita e auditável com a avaliação online (SC-011): uma tentativa corrigida.
export async function importarNotaAvaliacao({ tentativaId, periodoId, instrumento }) {
  const { data, error } = await supabase.rpc("importar_nota_avaliacao", {
    p_tentativa_id: tentativaId, p_periodo_letivo_id: periodoId, p_instrumento: instrumento,
  });
  if (error) throw error;
  return data;
}

// Notas visíveis da turma/disciplina/período (RLS: professor atribuído ou gestão).
export async function notasDoDiario({ turmaId, disciplinaId, periodoId }) {
  const { data, error } = await supabase
    .from("notas")
    .select("id, matricula_id, aluno_id, instrumento, nota, origem, updated_at")
    .eq("turma_id", turmaId).eq("disciplina_id", disciplinaId).eq("periodo_letivo_id", periodoId)
    .order("instrumento");
  if (error) throw error;
  return data ?? [];
}

// Tentativas corrigidas de uma avaliação (escopo SC-011 do professor).
export async function tentativasCorrigidas(avaliacaoId) {
  const { data, error } = await supabase
    .from("avaliacao_tentativas")
    .select("id, matricula_id, usuario_id, percentual, aprovada, numero_tentativa")
    .eq("avaliacao_id", avaliacaoId)
    .not("percentual", "is", null)
    .not("aprovada", "is", null)
    .order("numero_tentativa", { ascending: false });
  if (error) throw error;
  return data ?? [];
}

export async function fecharPeriodoLetivo(periodoId) {
  const { data, error } = await supabase.rpc("fechar_periodo_letivo", { p_periodo_letivo_id: periodoId });
  if (error) throw error;
  return data === true;
}

export async function corrigirNotaFechada({ notaId, novaNota, justificativa }) {
  const { data, error } = await supabase.rpc("corrigir_nota_fechada", {
    p_nota_id: notaId, p_nova_nota: Number(novaNota), p_justificativa: justificativa,
  });
  if (error) throw error;
  return data === true;
}

// Notas de uma matrícula (gestão) e trilha de correções (gestão).
export async function notasDaMatricula(matriculaId) {
  const { data, error } = await supabase
    .from("notas")
    .select("id, disciplina_id, periodo_letivo_id, instrumento, nota, origem")
    .eq("matricula_id", matriculaId)
    .order("instrumento");
  if (error) throw error;
  return data ?? [];
}

export async function correcoesDaNota(notaIds) {
  if (!notaIds?.length) return [];
  const { data, error } = await supabase
    .from("notas_correcoes")
    .select("id, nota_id, valor_anterior, valor_novo, justificativa, corrigido_em")
    .in("nota_id", notaIds)
    .order("corrigido_em", { ascending: false });
  if (error) throw error;
  return data ?? [];
}

export async function boletimMatricula(matriculaId) {
  const { data, error } = await supabase.rpc("boletim_matricula", { p_matricula_id: matriculaId });
  if (error) throw error;
  return data;
}

// Matrículas oficiais (com ano letivo) de um aluno visíveis ao usuário (aluno: a própria;
// responsável: alunos vinculados; gestão: escola).
export async function matriculasOficiaisDoAluno(alunoId) {
  const { data, error } = await supabase
    .from("matriculas")
    .select("id, turma_id, ano_letivo_id, situacao, data_matricula")
    .eq("usuario_id", alunoId)
    .not("ano_letivo_id", "is", null)
    .order("data_matricula", { ascending: false });
  if (error) throw error;
  return data ?? [];
}

// Avaliações online (SC-011) da turma e disciplina, para a importação explícita.
export async function avaliacoesDaTurmaDisciplina({ turmaId, disciplinaId }) {
  const { data, error } = await supabase
    .from("avaliacoes")
    .select("id, titulo, situacao")
    .eq("turma_id", turmaId)
    .eq("disciplina_id", disciplinaId)
    .order("created_at", { ascending: false });
  if (error) throw error;
  return data ?? [];
}
