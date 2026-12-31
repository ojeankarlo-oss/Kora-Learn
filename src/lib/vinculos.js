// Regras puras (sem Supabase) da tela de responsáveis (SC-008, PKG-1).
// A autorização e a integridade reais ficam no banco (RPCs criar_responsavel,
// criar_vinculo_responsavel, atualizar_vinculo_responsavel,
// revogar_vinculo_responsavel, RLS, helpers do portal e trigger da migration 054);
// aqui só se orienta a tela.

// Lista fechada, igual ao CHECK vinculos_responsavel_parentesco_ck_sc008 (ids ASCII).
export const PARENTESCOS = [
  { id: "pai", rotulo: "Pai" },
  { id: "mae", rotulo: "Mãe" },
  { id: "avo", rotulo: "Avô" },
  { id: "avoa", rotulo: "Avó" },
  { id: "tio", rotulo: "Tio" },
  { id: "tia", rotulo: "Tia" },
  { id: "irmao", rotulo: "Irmão" },
  { id: "irma", rotulo: "Irmã" },
  { id: "padrasto", rotulo: "Padrasto" },
  { id: "madrasta", rotulo: "Madrasta" },
  { id: "tutor", rotulo: "Tutor(a)" },
  { id: "outro", rotulo: "Outro" },
];

export function parentescoInfo(id) {
  return PARENTESCOS.find((p) => p.id === id) ?? null;
}

export function rotuloParentesco(id) {
  return parentescoInfo(id)?.rotulo ?? id ?? "";
}

const normalizar = (v) => String(v ?? "").trim().replace(/\s+/g, " ");
const EMAIL = /^[^@\s]+@[^@\s]+\.[^@\s]+$/;

// ISO (data ou timestamp) -> "dd/mm/aaaa" sem fuso, para exibir no histórico.
export function formatarData(iso) {
  if (!iso || typeof iso !== "string") return "";
  const [a, m, d] = iso.slice(0, 10).split("-");
  return a && m && d ? `${d}/${m}/${a}` : iso;
}

// Pré-validação só para orientar a gestão antes de chamar o banco. O banco valida
// tudo de novo (perfil, escola, duplicidade, e-mail) e é quem decide.
export function validarResponsavel({ nome, email, cpf, telefone }) {
  const n = normalizar(nome);
  if (!n) return "Informe o nome do responsável.";
  if (n.length > 120) return "O nome do responsável deve ter até 120 caracteres.";
  const e = String(email ?? "").trim().toLowerCase();
  if (!EMAIL.test(e)) return "Informe um e-mail válido: é por ele que o responsável ativa o acesso.";
  if (e.length > 254) return "E-mail longo demais.";
  const c = String(cpf ?? "").replace(/[^0-9]/g, "");
  if (c && c.length !== 11) return "O CPF deve ter 11 dígitos (ou ficar em branco).";
  const t = normalizar(telefone);
  if (t && (t.length < 8 || t.length > 20)) return "O telefone deve ter entre 8 e 20 caracteres (ou ficar em branco).";
  return null;
}

export function validarVinculo({ responsavelId, alunoId, parentesco }) {
  if (!responsavelId) return "Escolha o responsável.";
  if (!alunoId) return "Escolha o aluno.";
  if (responsavelId === alunoId) return "Responsável e aluno precisam ser pessoas diferentes.";
  if (!parentescoInfo(parentesco)) return "Escolha o parentesco.";
  return null;
}

export function validarRevogacao(motivo) {
  const m = normalizar(motivo);
  if (m.length < 3) return "Explique o motivo da revogação (pelo menos 3 caracteres).";
  if (m.length > 500) return "O motivo deve ter até 500 caracteres.";
  return null;
}

// ---------------------------------------------------------------------------
// Entrega do convite (SC-008, reaudit P2): o token vai no FRAGMENTO da URL
// (#/primeiro-acesso?convite=...). O fragmento nunca é enviado ao servidor, não
// entra no histórico de navegação após a limpeza, não aparece em logs HTTP nem
// em cabeçalho Referer (e index.html ainda define referrer no-referrer). Na
// abertura, main.jsx captura o token, limpa a barra de endereço na hora e guarda
// o valor só em sessionStorage (por aba, some ao fechar); PrimeiroAcesso usa e
// descarta. A proteção do fragmento é de transporte: expiração (24 h), uso único
// e vínculo de identidade continuam decididos no banco (migration 039).
// ---------------------------------------------------------------------------
export const CHAVE_CONVITE_PENDENTE = "kora.convite.pendente";
export const CONVITE_VALIDO = /^[0-9a-f]{64}$/i;

export function linkConvite(convite) {
  if (typeof window === "undefined" || !convite) return "";
  return `${window.location.origin}${window.location.pathname}#/primeiro-acesso?convite=${encodeURIComponent(convite)}`;
}

// Separa rota e convite de um hash ("#/primeiro-acesso?convite=...").
export function rotaDoHash(hash) {
  const h = String(hash ?? "");
  const i = h.indexOf("?");
  return i < 0 ? h : h.slice(0, i);
}

// Captura o convite do fragmento, apaga o segredo da barra de endereço e guarda o
// token (só se tiver o formato esperado) em sessionStorage. Retorna true quando
// havia convite no fragmento.
export function capturarConviteDaUrl(loc = window.location, hist = window.history, storage = window.sessionStorage) {
  const h = String(loc.hash ?? "");
  const i = h.indexOf("?");
  if (i < 0) return false;
  const params = new URLSearchParams(h.slice(i + 1));
  const token = params.get("convite");
  if (!token) return false;
  const limpa = `${loc.pathname}${loc.search}${h.slice(0, i)}`;
  hist.replaceState(hist.state ?? null, "", limpa);
  if (CONVITE_VALIDO.test(token)) storage.setItem(CHAVE_CONVITE_PENDENTE, token.toLowerCase());
  return true;
}

export function convitePendente(storage = window.sessionStorage) {
  const t = storage.getItem(CHAVE_CONVITE_PENDENTE);
  return t && CONVITE_VALIDO.test(t) ? t : null;
}

export function limparConvitePendente(storage = window.sessionStorage) {
  storage.removeItem(CHAVE_CONVITE_PENDENTE);
}

// Mensagens de banco que podem ser registradas/mostradas como estão (lista fechada).
const MENSAGENS_SEGURAS = new Set([
  "identidade ou convite invalido", "identidade nao elegivel", "cadastro ausente ou ambiguo",
  "convite invalido", "convite institucional requerido", "vinculo indisponivel",
  "staff ativo requerido", "cadastro nao elegivel", "unidade fora do tenant",
]);

// Nunca registra em console/telemetria objetos crus do Supabase (podem carregar
// detalhes, hints, URLs ou o convite): devolve só { code, message } sanitizados.
export function erroSeguro(erro) {
  const code = typeof erro?.code === "string" && /^[0-9A-Z]{5}$/.test(erro.code) ? erro.code : null;
  const msg = typeof erro?.message === "string" ? erro.message : "";
  let message = "erro desconhecido";
  if (Object.prototype.hasOwnProperty.call(MENSAGENS, msg) || MENSAGENS_SEGURAS.has(msg)) message = msg;
  else if (msg.startsWith("permission denied for function ")) message = "permission denied for function";
  else if (msg.startsWith("permission denied for table ")) message = "permission denied for table";
  else if (msg.startsWith("new row violates row-level security policy")) message = "row-level security";
  else if (erro?.name === "TypeError" || code === null && !erro?.code) message = "falha de conexao";
  return { code, message };
}

// Texto exibido na interface para erros do primeiro acesso: só a lista fechada;
// qualquer outra mensagem vira um texto genérico (nunca ecoa a URL ou o token).
export function mensagemPrimeiroAcesso(msg) {
  if (msg === "identidade ou convite invalido" || msg === "convite invalido") return "O link do convite é inválido ou expirou. Peça um novo à escola.";
  if (msg === "cadastro ausente ou ambiguo") return "Este link não corresponde ao e-mail informado. Use o e-mail do cadastro.";
  if (msg === "identidade nao elegivel") return "Esta conta já ativou o acesso. Entre com seu login.";
  if (msg === "convite institucional requerido") return "Abra o link enviado pela escola para ativar o acesso.";
  if (msg === "senha recusada") return "Senha não aceita. Use de 8 a 72 caracteres e evite senhas fáceis.";
  return "Não foi possível ativar o acesso. Confira os dados ou peça um novo convite à escola.";
}

export function mascararConvite(convite) {
  if (!convite) return "";
  return convite.length <= 8 ? "•".repeat(convite.length) : `${convite.slice(0, 4)}…${convite.slice(-4)}`;
}

// Mensagens exatas da migration 054 (e do modelo de convite da 039) -> texto para a
// gestão. Mensagens desconhecidas caem no genérico pelo código: nunca se inventa
// um sucesso.
const MENSAGENS = {
  "gestao ativa da escola requerida": "Sem permissão: só a gestão da escola pode cadastrar responsáveis e gerenciar vínculos.",
  "staff ativo requerido": "Sem permissão para emitir convite.",
  "cadastro nao elegivel": "Este cadastro já ativou o acesso ou está inativo.",
  "escrita fora da escola da sessao": "Sem permissão para alterar dados de outra escola.",
  "nome do responsavel invalido": "Informe um nome de responsável com até 120 caracteres.",
  "email do responsavel invalido": "Informe um e-mail válido.",
  "cpf do responsavel invalido": "O CPF deve ter 11 dígitos.",
  "telefone do responsavel invalido": "O telefone deve ter entre 8 e 20 caracteres.",
  "ja existe usuario com este email nesta escola": "Já existe um usuário com esse e-mail nesta escola.",
  "unidade fora do tenant": "Unidade não pertence a esta escola.",
  "parentesco invalido": "Escolha um parentesco da lista.",
  "indicadores do vinculo invalidos": "Indicadores do vínculo inválidos.",
  "responsavel e aluno invalidos": "Responsável e aluno precisam ser pessoas diferentes.",
  "responsavel nao encontrado nesta escola": "Responsável não encontrado nesta escola (ou sem perfil de responsável).",
  "aluno nao encontrado nesta escola": "Aluno não encontrado nesta escola.",
  "usuario nao e um responsavel ativo": "O responsável precisa ter perfil de responsável e estar ativo nesta escola.",
  "usuario nao e um aluno ativo": "O aluno precisa ter perfil de aluno e estar ativo nesta escola.",
  "ja existe vinculo ativo entre este responsavel e este aluno": "Este responsável já está vinculado a este aluno.",
  "vinculo deve ser criado ativo e sem dados de revogacao": "Vínculo inválido.",
  "campos estruturais do vinculo sao imutaveis": "Sem permissão para alterar responsável ou aluno de um vínculo.",
  "vinculo revogado e imutavel": "Vínculo revogado: fica só para consulta. Para reativar, crie um novo vínculo.",
  "vinculo ativo nao aceita dados de revogacao": "Vínculo ativo não aceita dados de revogação.",
  "motivo da revogacao obrigatorio (minimo 3 caracteres)": "Explique o motivo da revogação.",
  "motivo da revogacao invalido": "Explique o motivo da revogação (3 a 500 caracteres).",
  "vinculo ja revogado": "Este vínculo já foi revogado.",
  "vinculo nao encontrado nesta escola": "Vínculo não encontrado nesta escola.",
};

export function mensagemErroVinculo(erro) {
  const msg = erro?.message;
  if (msg && MENSAGENS[msg]) return MENSAGENS[msg];
  if (typeof msg === "string" && msg.startsWith("permission denied for function ")) return "Sem permissão para esta operação.";
  const code = erro?.code;
  if (code === "42501") return "Sem permissão para esta operação.";
  if (code === "23505") return "Registro duplicado.";
  if (code === "23514" || code === "22023") return "Dados inválidos para esta escola.";
  if (!code || erro?.name === "TypeError") return "Falha de conexão. Verifique a internet e tente novamente.";
  return "Não foi possível concluir a operação. Tente novamente.";
}
