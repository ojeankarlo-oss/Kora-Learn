// KORA LEARN — primeiro acesso por convite, com cadastro público DESLIGADO.
// Regras puras da Edge Function ativar-convite (testáveis em Node, sem rede).
//
// Só quem tem um convite válido (emitido por criar_convite_vinculo, migration 039:
// gestão da própria escola, 24 h, uso único) cria uma identidade, e só para o
// e-mail do cadastro. Quem pede NÃO escolhe senha: ter o link do convite não prova
// posse do e-mail. O Auth envia o e-mail de convite e a senha só é definida na
// sessão aberta por ele. Aqui nada é vinculado nem consumido: isso continua em
// vincular_minha_conta, que exige o e-mail confirmado.
const CONVITE = /^[0-9a-f]{64}$/i;
const EMAIL = /^[^@\s]+@[^@\s]+\.[^@\s]+$/;

const recusa = (status, erro) => ({ status, corpo: { erro } });

export async function ativarConvite(entrada, deps) {
  const email = typeof entrada?.email === "string" ? entrada.email.trim().toLowerCase() : "";
  const convite = typeof entrada?.convite === "string" ? entrada.convite.toLowerCase() : "";
  if (!CONVITE.test(convite)) return recusa(403, "convite invalido");
  if (!EMAIL.test(email) || email.length > 254) return recusa(400, "cadastro ausente ou ambiguo");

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

  // Conta já confirmada nunca é tocada. Identidade ainda não confirmada recebe senha
  // aleatória ANTES do envio: nenhuma senha anterior à prova de posse sobrevive.
  if (await deps.prepararIdentidade(email) === "confirmada") return { status: 200, corpo: { estado: "conta_existente" } };
  const enviado = await deps.enviarConvite(email);
  return { status: 200, corpo: { estado: enviado ? "confirmacao_enviada" : "confirmacao_pendente" } };
}
