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

// Link do primeiro acesso com o convite (mesma tela de aluno/professor).
export function linkConvite(convite) {
  if (typeof window === "undefined" || !convite) return "";
  return `${window.location.origin}${window.location.pathname}?convite=${encodeURIComponent(convite)}`;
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
