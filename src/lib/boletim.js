// Regras puras de exibição do boletim e do diário de notas (SC-012, PKG-3).
// Cálculos oficiais (médias, frequência, situação) vêm do banco (boletim_matricula).

export const SITUACOES_DISCIPLINA = {
  em_curso: "Em curso",
  pendente: "Pendente",
  aprovado_na_disciplina: "Aprovado",
  abaixo_da_media: "Abaixo da média — aguarda análise",
  frequencia_insuficiente: "Frequência insuficiente — aguarda análise",
};

export const RESULTADOS = {
  em_curso: "Ano letivo em curso",
  pendente: "Pendente",
  aprovado: "Aprovado",
  pendente_de_analise: "Pendente de análise da escola",
};

export function rotuloSituacaoDisciplina(s) { return SITUACOES_DISCIPLINA[s] ?? s ?? ""; }
export function rotuloResultado(s) { return RESULTADOS[s] ?? s ?? ""; }

// 7.375 -> "7,38"; null/undefined -> "—" (nota ausente NUNCA vira zero na tela).
export function formatarNota(v) {
  if (v === null || v === undefined || v === "") return "—";
  const n = Number(v);
  if (!Number.isFinite(n)) return "—";
  return n.toLocaleString("pt-BR", { minimumFractionDigits: 2, maximumFractionDigits: 2 });
}

export function formatarFrequencia(v) {
  if (v === null || v === undefined) return "—";
  const n = Number(v);
  return Number.isFinite(n) ? `${n.toLocaleString("pt-BR", { minimumFractionDigits: 0, maximumFractionDigits: 2 })}%` : "—";
}

// Aceita "7,5" ou "7.5"; devolve número com no máximo 2 casas, ou null se inválido.
export function lerNota(texto) {
  const s = String(texto ?? "").trim().replace(",", ".");
  if (!/^\d{1,2}(\.\d{1,2})?$/.test(s)) return null;
  const n = Number(s);
  return n >= 0 && n <= 10 ? n : null;
}

// Média do período exibida no diário, a partir das notas visíveis (pré-visualização;
// o boletim oficial é calculado no banco). Sem notas: null.
export function mediaPrevia(notas) {
  const v = (notas ?? []).map((n) => Number(n.nota)).filter((n) => Number.isFinite(n));
  if (!v.length) return null;
  const m = v.reduce((a, b) => a + b, 0) / v.length;
  return Math.round((m + Number.EPSILON) * 100) / 100;
}

export const MENSAGENS = {
  "professor sem atribuicao ativa nesta turma e disciplina": "Sem permissão: você não tem atribuição ativa nesta turma e disciplina.",
  "gestao ativa da escola requerida": "Sem permissão: somente a gestão da escola.",
  "nota deve estar entre 0 e 10 com ate duas casas decimais": "A nota deve estar entre 0 e 10, com até duas casas decimais.",
  "instrumento de avaliacao invalido": "Informe o nome da avaliação (ex.: Prova 1).",
  "notas so podem ser lancadas com o ano letivo em andamento": "Notas só podem ser lançadas com o ano letivo em andamento.",
  "periodo fechado: correcao somente pela gestao com justificativa": "Período fechado: a correção é feita pela gestão, com justificativa.",
  "matricula nao esta ativa": "A matrícula deste estudante não está ativa.",
  "nota importada da avaliacao online nao pode ser alterada": "Nota importada da avaliação online não pode ser alterada.",
  "tentativa incompativel ou sem correcao concluida": "Tentativa indisponível ou ainda sem correção concluída.",
  "tentativa ja importada ou instrumento ja usado neste periodo": "Esta tentativa já foi importada ou o nome da avaliação já existe neste período.",
  "periodo ja fechado": "Este período já está fechado.",
  "feche antes os periodos anteriores": "Feche antes os períodos anteriores.",
  "periodo so pode ser fechado com o ano letivo em andamento": "O período só pode ser fechado com o ano letivo em andamento.",
  "justificativa obrigatoria (minimo 15 caracteres)": "Justificativa obrigatória (mínimo de 15 caracteres).",
  "periodo aberto: altere pelo lancamento regular": "Período aberto: a nota deve ser alterada pelo professor no lançamento regular.",
  "nova nota igual a nota atual": "A nova nota é igual à atual.",
  "nota nao encontrada nesta escola": "Nota não encontrada nesta escola.",
  "regras de avaliacao congeladas apos o inicio do ano letivo": "As regras de avaliação ficam congeladas depois do início do ano letivo.",
  "regras de avaliacao invalidas": "Regras inválidas: média de 0 a 10 e frequência de 0 a 100%.",
  "boletim nao disponivel": "Boletim não disponível.",
  "turma nao disponivel": "Turma não disponível.",
};

export function mensagemErroNotas(erro) {
  const msg = erro?.message;
  if (msg && Object.prototype.hasOwnProperty.call(MENSAGENS, msg)) return MENSAGENS[msg];
  const code = erro?.code;
  if (code === "42501") return "Sem permissão para esta operação.";
  if (code === "23505") return "Registro duplicado.";
  if (code === "23514" || code === "22023") return "Dados inválidos para esta turma, período ou ano letivo.";
  if (!code || erro?.name === "TypeError") return "Falha de conexão. Verifique a internet e tente novamente.";
  return "Não foi possível concluir a operação. Tente novamente.";
}
