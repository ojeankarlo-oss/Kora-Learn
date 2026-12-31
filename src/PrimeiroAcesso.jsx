import React, { useState } from "react";
import { primeiroAcesso } from "./lib/api";
import { convitePendente, limparConvitePendente, mensagemPrimeiroAcesso } from "./lib/vinculos";
import ControleAcessibilidade from "./AcessibilidadeControle";
import { aplicarAcessibilidade } from "./theme";

const T_BASE = {
  ink: "#10201A",
  forest: "#17604A",
  forestDark: "#0E4536",
  muted: "#6B8F7A",
  bg: "#F4F9F6",
  line: "#D0E6DA",
};

const FONT = "'Archivo', 'Inter', sans-serif";

function LogoKora({ light = false, size = 32, T }) {
  const c = light ? "#FFFFFF" : T.forest;
  return (
    <svg width={size * 3.2} height={size} viewBox="0 0 128 40" fill="none">
      <rect width="40" height="40" rx="10" fill={light ? "#FFFFFF22" : "#E8F8EF"} />
      <text x="20" y="28" textAnchor="middle" fontFamily={FONT} fontSize="22" fontWeight="800" fill={c}>K</text>
      <text x="55" y="28" fontFamily={FONT} fontSize="20" fontWeight="700" fill={c}>KORA</text>
      <text x="55" y="38" fontFamily={FONT} fontSize="9" fontWeight="400" fill={light ? "#FFFFFF88" : T.muted} letterSpacing="2">LEARN</text>
    </svg>
  );
}

const INFO_ESTADO = {
  confirmacao_enviada: "Enviamos um e-mail para você. Mantenha esta página aberta, abra a mensagem neste mesmo navegador e crie sua senha pelo link. Se pedir de novo, vale só o e-mail mais recente.",
  confirmacao_pendente: "Não conseguimos enviar o e-mail agora. Aguarde alguns minutos e tente de novo.",
  conta_existente: "Este e-mail já foi confirmado. Volte ao login e entre com sua senha para concluir. Se ainda não criou uma senha, use a recuperação de senha.",
};

export default function PrimeiroAcesso() {
  const [email, setEmail] = useState("");
  const [erro, setErro] = useState("");
  const [info, setInfo] = useState("");
  const [loading, setLoading] = useState(false);
  const [prefFonte, setPrefFonte] = useState("normal");
  const [altoContraste, setAltoContraste] = useState(false);
  const T = aplicarAcessibilidade(T_BASE, { prefFonte, altoContraste });

  async function handleSubmit(e) {
    e.preventDefault();
    setErro("");
    setInfo("");

    if (!email.trim()) {
      setErro("Informe seu e-mail.");
      return;
    }
    setLoading(true);
    try {
      // Convite capturado do fragmento por main.jsx (sessionStorage). O ?convite= na
      // query continua aceito só por compatibilidade com links antigos do fluxo 039.
      const convite = convitePendente() ?? new URLSearchParams(window.location.search).get("convite");
      if (!convite) {
        setErro(mensagemPrimeiroAcesso("convite institucional requerido"));
        return;
      }
      // O convite continua guardado: só é usado no login, com o e-mail confirmado.
      const estado = await primeiroAcesso(email.trim(), convite);
      setInfo(INFO_ESTADO[estado] ?? INFO_ESTADO.confirmacao_pendente);
    } catch (e) {
      // Só texto da lista fechada; nunca ecoa URL, token ou detalhe.
      const msg = e?.message || "";
      if (msg === "convite invalido") limparConvitePendente();
      setErro(mensagemPrimeiroAcesso(msg));
    } finally {
      setLoading(false);
    }
  }

  return (
    <div style={{ minHeight: "100vh", background: T.forestDark, display: "flex", alignItems: "center", justifyContent: "center", padding: 24, fontFamily: FONT, zoom: "var(--kl-font-scale)" }}>
      <ControleAcessibilidade prefFonte={prefFonte} altoContraste={altoContraste} onFonte={setPrefFonte} onContraste={setAltoContraste} T={T} />
      <div style={{ width: "100%", maxWidth: 420, background: "#fff", borderRadius: 22, padding: 24, boxShadow: "0 8px 30px #00000022" }}>
        <div style={{ textAlign: "center", marginBottom: 18 }}>
          <LogoKora light={false} size={30} T={T} />
          <div style={{ fontSize: 13, color: T.muted, marginTop: 8, lineHeight: 1.5 }}>
            Informe o e-mail do seu cadastro na escola. Enviaremos um link para você criar sua senha.
          </div>
        </div>
        <form onSubmit={handleSubmit}>
          <label style={{ display: "block", fontSize: 12, fontWeight: 600, color: T.muted, marginBottom: 4 }}>E-mail</label>
          <input type="email" value={email} onChange={(e) => setEmail(e.target.value)} placeholder="seu@email.com" style={{ width: "100%", boxSizing: "border-box", padding: "10px 12px", borderRadius: 10, border: `1.5px solid ${T.line}`, fontSize: 14, marginBottom: 12 }} />

          {erro && <div style={{ marginBottom: 10, padding: "8px 10px", borderRadius: 8, background: "#FCECEA", color: "#B93B2D", fontSize: 13 }}>{erro}</div>}
          {info && <div style={{ marginBottom: 10, padding: "8px 10px", borderRadius: 8, background: "#EAF6F0", color: T.forest, fontSize: 13 }}>{info}</div>}

          <button type="submit" disabled={loading} style={{ width: "100%", padding: "12px 14px", borderRadius: 12, border: "none", background: loading ? T.muted : T.forest, color: "#fff", fontWeight: 700, fontSize: 14, cursor: loading ? "not-allowed" : "pointer" }}>
            {loading ? "Enviando..." : "Receber e-mail de ativação"}
          </button>
        </form>
        <button onClick={() => { window.location.hash = "#/"; }} style={{ width: "100%", marginTop: 10, background: "transparent", border: "none", color: T.forest, fontWeight: 600, fontSize: 13 }}>
          Voltar ao login
        </button>
      </div>
    </div>
  );
}
