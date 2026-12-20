// Regras puras (sem Supabase) da tela de matrícula oficial (SC-009, PKG-2).
// A decisão real é do banco (migration 055); aqui só se orienta a tela.

// Ocupação por turma a partir das matrículas ativas do ano.
export function ocupacaoPorTurma(matriculas) {
  const mapa = {};
  for (const m of matriculas ?? []) {
    if (!m?.turma_id) continue;
    mapa[m.turma_id] = (mapa[m.turma_id] ?? 0) + 1;
  }
  return mapa;
}

// { ocupadas, limite, livres, lotada } — limite null = sem limite de vagas.
export function vagasDaTurma(turma, ocupacao) {
  const ocupadas = ocupacao?.[turma?.id] ?? 0;
  const limite = Number.isInteger(turma?.max_alunos) ? turma.max_alunos : null;
  if (limite == null) return { ocupadas, limite: null, livres: null, lotada: false };
  const livres = Math.max(limite - ocupadas, 0);
  return { ocupadas, limite, livres, lotada: livres === 0 };
}

export function rotuloVagas(v) {
  if (!v) return "";
  if (v.limite == null) return `${v.ocupadas} matriculado${v.ocupadas === 1 ? "" : "s"} · sem limite`;
  return v.lotada ? `${v.ocupadas}/${v.limite} · lotada` : `${v.ocupadas}/${v.limite} · ${v.livres} vaga${v.livres === 1 ? "" : "s"}`;
}

export function validarNovoEstudante({ nome, email, cpf, telefone }) {
  if (!nome || !String(nome).trim()) return "Informe o nome do estudante.";
  if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(String(email ?? "").trim())) return "Informe um e-mail válido do estudante.";
  const digitos = String(cpf ?? "").replace(/\D/g, "");
  if (digitos && digitos.length !== 11) return "O CPF deve ter 11 dígitos.";
  const tel = String(telefone ?? "").trim();
  if (tel && (tel.length < 8 || tel.length > 20)) return "Telefone inválido.";
  return null;
}

// Mensagens exatas da migration 055 (e das reutilizadas da 039/042) -> texto da tela.
export const MENSAGENS = {
  "gestao ativa da escola requerida": "Sem permissão: só a gestão da escola cadastra estudantes e faz matrículas.",
  "escrita fora da escola da sessao": "Sem permissão para alterar dados de outra escola.",
  "nome do estudante invalido": "Informe um nome de estudante com até 120 caracteres.",
  "email do estudante invalido": "Informe um e-mail válido do estudante.",
  "cpf do estudante invalido": "O CPF deve ter 11 dígitos.",
  "telefone do estudante invalido": "Telefone inválido.",
  "unidade nao encontrada ou inativa nesta escola": "Unidade não encontrada ou inativa nesta escola.",
  "ja existe estudante com este cpf nesta escola": "Já existe um estudante com esse CPF nesta escola.",
  "ja existe usuario com este email nesta escola": "Já existe um cadastro com esse e-mail nesta escola.",
  "estudante nao encontrado ou inativo nesta escola": "Estudante não encontrado ou inativo nesta escola.",
  "turma nao encontrada nesta escola": "Turma não encontrada nesta escola.",
  "turma sem ano letivo: matricula oficial exige turma do SC-005": "Esta turma não pertence a um ano letivo: use uma turma criada em \"Ano letivo e turmas\".",
  "turma inativa nao aceita matricula": "A turma está inativa e não aceita matrículas.",
  "ano letivo encerrado nao aceita matricula": "O ano letivo está encerrado e não aceita matrículas.",
  "curso nao encontrado ou inativo nesta escola": "O curso da turma está inativo nesta escola.",
  "estudante ja possui matricula nesta turma": "Este estudante já tem matrícula nesta turma.",
  "estudante ja possui matricula ativa neste curso e ano letivo": "Este estudante já está matriculado em outra turma deste curso neste ano letivo.",
  "turma sem vagas disponiveis": "A turma não tem vagas disponíveis.",
  "matricula em turma com vagas exige isolamento read committed ou serializable": "Não foi possível reservar a vaga. Tente novamente.",
};

export function mensagemErroMatricula(erro) {
  const msg = erro?.message;
  if (msg && Object.prototype.hasOwnProperty.call(MENSAGENS, msg)) return MENSAGENS[msg];
  const code = erro?.code;
  if (code === "42501") return "Sem permissão para esta operação.";
  if (code === "23505") return "Registro duplicado.";
  if (code === "23514" || code === "22023") return "Dados inválidos para esta escola, turma ou ano letivo.";
  if (!code || erro?.name === "TypeError") return "Falha de conexão. Verifique a internet e tente novamente.";
  return "Não foi possível concluir a operação. Tente novamente.";
}
