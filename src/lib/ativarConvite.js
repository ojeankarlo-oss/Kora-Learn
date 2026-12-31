// KORA LEARN — primeiro acesso por convite, com cadastro público DESLIGADO.
// Regras puras da Edge Function ativar-convite (testáveis em Node, sem rede).
//
// Só quem tem um convite válido (emitido por criar_convite_vinculo, migration 039:
// gestão da própria escola, 24 h, uso único) cria uma identidade, e só para o
// e-mail do cadastro. A identidade nasce SEM e-mail confirmado. Aqui nada é
// vinculado nem consumido: isso continua em vincular_minha_conta, que exige o
// e-mail confirmado.
const CONVITE = /^[0-9a-f]{64}$/i;
const EMAIL = /^[^@\s]+@[^@\s]+\.[^@\s]+$/;

const recusa = (status, erro) => ({ status, corpo: { erro } });

export async function ativarConvite(entrada, deps) {
  const email = typeof entrada?.email === "string" ? entrada.email.trim().toLowerCase() : "";
  const senha = typeof entrada?.senha === "string" ? entrada.senha : "";
  const convite = typeof entrada?.convite === "string" ? entrada.convite.toLowerCase() : "";
  if (!CONVITE.test(convite)) return recusa(403, "convite invalido");
  if (!EMAIL.test(email) || email.length > 254) return recusa(400, "cadastro ausente ou ambiguo");
  // 72 bytes é o limite do bcrypt usado pelo Auth.
  if (senha.length < 8 || new TextEncoder().encode(senha).length > 72) return recusa(400, "senha recusada");

  const registro = await deps.buscarConvite(await deps.hash(convite));
  if (!registro || registro.consumed_at || !(Date.parse(registro.expires_at) > deps.agora())) {
    return recusa(403, "convite invalido");
  }
  const usuario = await deps.buscarUsuario(registro.usuario_id);
  if (!usuario || usuario.tenant_id !== registro.tenant_id || usuario.ativo !== true
      || usuario.auth_user_id || usuario.perfil === "super_admin") {
    return recusa(403, "convite invalido");
  }
  if (String(usuario.email ?? "").trim().toLowerCase() !== email) return recusa(403, "cadastro ausente ou ambiguo");

  const criacao = await deps.criarIdentidade(email, senha); // "criada" | "existente" | "senha_recusada"
  if (criacao === "senha_recusada") return recusa(400, "senha recusada");
  // Conta existente: a senha dela NUNCA é trocada aqui; só se reenvia a confirmação
  // (sem efeito quando o e-mail já está confirmado).
  const enviado = await deps.enviarConfirmacao(email);
  if (criacao === "existente") return { status: 200, corpo: { estado: "conta_existente" } };
  return { status: 200, corpo: { estado: enviado ? "confirmacao_enviada" : "confirmacao_pendente" } };
}
