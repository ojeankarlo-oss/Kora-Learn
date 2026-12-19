// Regras puras (sem Supabase) da tela de ano letivo, períodos e turmas (SC-005,
// PR-PILOT-01). A autorização e a integridade reais ficam no banco (RPCs
// criar_ano_letivo / criar_periodo_letivo / alterar_situacao_ano_letivo /
// criar_turma, RLS e triggers da migration 053); aqui só se orienta a tela.

export const REGIMES = [
  { id: "bimestral", rotulo: "Bimestral", periodo: "bimestre", max: 4 },
  { id: "trimestral", rotulo: "Trimestral", periodo: "trimestre", max: 3 },
  { id: "semestral", rotulo: "Semestral", periodo: "semestre", max: 2 },
  { id: "personalizado", rotulo: "Personalizado", periodo: "período", max: 12 },
];

// Ofertas (calendários simultâneos): mesmo vocabulário de cursos.nivel + regular e
// contraturno. Lista fechada, igual ao CHECK anos_letivos_oferta_ck da migration 053.
export const OFERTAS = [
  { id: "regular", rotulo: "Ensino regular" },
  { id: "eja", rotulo: "EJA" },
  { id: "tecnico", rotulo: "Técnico" },
  { id: "contraturno", rotulo: "Contraturno" },
  { id: "livre", rotulo: "Cursos livres" },
  { id: "graduacao", rotulo: "Graduação" },
  { id: "pos", rotulo: "Pós-graduação" },
];

export function rotuloOferta(oferta) {
  return OFERTAS.find((o) => o.id === oferta)?.rotulo ?? oferta ?? "";
}

// Só o ano em planejamento aceita correção de nome, datas, divisão e oferta.
export function podeCorrigir(ano) {
  return ano?.situacao === "planejamento";
}

export const SITUACOES = {
  planejamento: "Em planejamento",
  em_andamento: "Em andamento",
  encerrado: "Encerrado",
};

export function regimeInfo(regime) {
  return REGIMES.find((r) => r.id === regime) ?? null;
}

export function rotuloSituacao(situacao) {
  return SITUACOES[situacao] ?? situacao ?? "";
}

// Próxima situação permitida (o banco só aceita avançar; encerrado é final).
export function proximaSituacao(situacao) {
  if (situacao === "planejamento") return "em_andamento";
  if (situacao === "em_andamento") return "encerrado";
  return null;
}

// Menor ordem ainda livre dentro do limite do regime; null quando completo.
export function proximaOrdem(periodos, regime) {
  const info = regimeInfo(regime);
  if (!info) return null;
  const usadas = new Set((periodos ?? []).map((p) => Number(p.ordem)));
  for (let ordem = 1; ordem <= info.max; ordem += 1) {
    if (!usadas.has(ordem)) return ordem;
  }
  return null;
}

// Nome sugerido para o período ("2º bimestre"); o gestor pode trocar.
export function nomeSugeridoPeriodo(ordem, regime) {
  const info = regimeInfo(regime);
  if (!info || !ordem) return "";
  return `${ordem}º ${info.periodo}`;
}

// "2027-02-01" -> "01/02/2027" sem fuso (datas do banco são date, não timestamp).
export function formatarData(iso) {
  if (!iso || typeof iso !== "string") return "";
  const [a, m, d] = iso.slice(0, 10).split("-");
  return a && m && d ? `${d}/${m}/${a}` : iso;
}

// Pré-validação só para orientar o gestor antes de chamar o banco. O banco
// valida tudo de novo (datas, sobreposição, ordem, escola) e é quem decide.
export function validarAnoLetivo({ nome, dataInicio, dataFim, regime, oferta }) {
  if (!nome || !String(nome).trim()) return "Informe o nome do ano letivo.";
  if (!dataInicio || !dataFim) return "Informe o início e o término do ano letivo.";
  if (dataFim <= dataInicio) return "O término precisa ser depois do início.";
  if (!regimeInfo(regime)) return "Escolha como o ano é dividido (bimestres, trimestres, semestres ou personalizado).";
  if (!OFERTAS.some((o) => o.id === oferta)) return "Escolha a oferta do calendário (ensino regular, EJA etc.).";
  return null;
}

export function validarPeriodo({ ordem, nome, dataInicio, dataFim }, ano) {
  if (!ordem) return "Este ano letivo já tem todos os períodos do regime.";
  if (!nome || !String(nome).trim()) return "Informe o nome do período.";
  if (!dataInicio || !dataFim) return "Informe o início e o término do período.";
  if (dataFim < dataInicio) return "O término do período precisa ser igual ou posterior ao início.";
  if (ano && (dataInicio < ano.data_inicio || dataFim > ano.data_fim)) return "O período precisa estar dentro das datas do ano letivo.";
  return null;
}

export function validarTurma({ nome, cursoId, unidadeId, maxAlunos }) {
  if (!nome || !String(nome).trim()) return "Informe o nome da turma.";
  if (!cursoId) return "Escolha o curso da turma.";
  if (!unidadeId) return "Escolha a unidade da turma.";
  if (maxAlunos !== "" && maxAlunos != null) {
    const n = Number(maxAlunos);
    if (!Number.isInteger(n) || n < 1 || n > 1000) return "A capacidade deve ser um número inteiro entre 1 e 1000.";
  }
  return null;
}

// Mensagens exatas da migration 053 -> texto para o gestor. Mensagens
// desconhecidas caem no genérico pelo código: nunca se inventa um sucesso.
const MENSAGENS = {
  "gestao ativa da escola requerida": "Sem permissão: só a gestão da escola pode configurar o ano letivo e criar turmas.",
  "escrita fora da escola da sessao": "Sem permissão para alterar dados de outra escola.",
  "ano letivo nao encontrado nesta escola": "Ano letivo não encontrado nesta escola.",
  "ano letivo sobreposto a outro ano letivo da mesma oferta nesta escola": "As datas se sobrepõem a outro ano letivo da mesma oferta nesta escola.",
  "ja existe ano letivo com este nome nesta oferta da escola": "Já existe um ano letivo com esse nome nesta oferta.",
  "oferta do ano letivo invalida": "Escolha uma oferta válida.",
  "ano letivo so pode ser corrigido em planejamento": "O ano letivo só pode ser corrigido enquanto estiver em planejamento.",
  "periodo so pode ser corrigido com o ano em planejamento": "O período só pode ser corrigido enquanto o ano letivo estiver em planejamento.",
  "periodo letivo nao encontrado nesta escola": "Período não encontrado nesta escola.",
  "regime incompativel com os periodos ja cadastrados": "A nova divisão não comporta os períodos já cadastrados.",
  "datas do ano letivo deixariam periodos ou turmas fora do ano": "As novas datas deixariam períodos ou turmas fora do ano letivo.",
  "periodo fora das datas do ano letivo": "O período precisa estar dentro das datas do ano letivo.",
  "periodo sobreposto a outro periodo do mesmo ano letivo": "As datas se sobrepõem a outro período deste ano letivo.",
  "ordem do periodo incoerente com as datas dos demais periodos": "A ordem do período não combina com as datas dos outros períodos.",
  "ja existe periodo com esta ordem neste ano letivo": "Já existe um período com essa ordem neste ano letivo.",
  "ano letivo encerrado nao aceita alteracao de periodos": "O ano letivo está encerrado: os períodos não podem mais mudar.",
  "ano letivo encerrado nao pode ser alterado": "O ano letivo está encerrado e não pode mais ser alterado.",
  "situacao do ano letivo so avanca (planejamento, em_andamento, encerrado)": "A situação do ano letivo só avança: planejamento, em andamento, encerrado.",
  "ano letivo encerrado nao aceita novas turmas": "O ano letivo está encerrado: não é possível criar turmas nele.",
  "curso nao encontrado ou inativo nesta escola": "Curso não encontrado ou inativo nesta escola.",
  "unidade nao encontrada ou inativa nesta escola": "Unidade não encontrada ou inativa nesta escola.",
  "datas da turma fora do ano letivo": "As datas da turma precisam estar dentro do ano letivo.",
  "ja existe turma com este nome neste ano letivo, curso e unidade": "Já existe uma turma com esse nome neste ano letivo, curso e unidade.",
  "nome da turma invalido": "Informe um nome de turma com até 80 caracteres.",
  "capacidade da turma invalida": "A capacidade deve ser um número inteiro entre 1 e 1000.",
  "datas do ano letivo invalidas": "Datas do ano letivo inválidas (o término deve ser depois do início, com no máximo 2 anos).",
  "datas do periodo invalidas": "Datas do período inválidas.",
  "regime do ano letivo invalido": "Escolha um regime válido.",
};

export function mensagemErroAnoLetivo(erro) {
  const msg = erro?.message;
  if (msg && MENSAGENS[msg]) return MENSAGENS[msg];
  if (typeof msg === "string" && msg.startsWith("ordem do periodo excede o regime")) {
    return "Este ano letivo já tem todos os períodos permitidos pelo regime.";
  }
  const code = erro?.code;
  if (code === "42501") return "Sem permissão para esta operação.";
  if (code === "23505") return "Registro duplicado.";
  if (code === "23514" || code === "22023") return "Dados inválidos para esta escola ou ano letivo.";
  if (!code || erro?.name === "TypeError") return "Falha de conexão. Verifique a internet e tente novamente.";
  return "Não foi possível concluir a operação. Tente novamente.";
}
