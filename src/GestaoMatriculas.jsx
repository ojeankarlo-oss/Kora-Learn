import React, { useCallback, useEffect, useMemo, useState } from "react";
import { UserPlus, Loader2, RefreshCw } from "lucide-react";
import { listarAnosLetivos, listarTurmasDoAnoLetivo } from "./lib/api";
import { cadastrarEstudante, matricularEstudante, matriculasAtivasDoAno, listarEstudantesAtivos } from "./lib/apiMatriculas";
import { ocupacaoPorTurma, vagasDaTurma, rotuloVagas, validarNovoEstudante, mensagemErroMatricula } from "./lib/matriculas";
import { rotuloOferta, rotuloSituacao } from "./lib/anoLetivo";
import { linkConvite } from "./lib/vinculos";

// SC-009 (PKG-2): cadastro de estudante pela gestão e matrícula oficial em turma de um
// ano letivo aberto. A tela só orienta: escola, curso, unidade, ano, duplicidade e vagas
// (sob trava) são decididos no banco (migration 055).
export default function GestaoMatriculas({ T, toast, onMatriculado }) {
  const corLine = T?.line || "#DDE5E1";
  const corMuted = T?.muted || "#5C6E67";
  const corInk = T?.ink || "#10201A";
  const corForest = T?.forest || "#17604A";
  const corDanger = T?.danger || "#C24A3F";

  const [anos, setAnos] = useState(null);
  const [anoId, setAnoId] = useState("");
  const [turmas, setTurmas] = useState([]);
  const [ativas, setAtivas] = useState([]);
  const [estudantes, setEstudantes] = useState([]);
  const [erro, setErro] = useState("");
  const [turmaId, setTurmaId] = useState("");
  const [modo, setModo] = useState("existente");
  const [alunoId, setAlunoId] = useState("");
  const [novo, setNovo] = useState({ nome: "", email: "", cpf: "", telefone: "" });
  const [salvando, setSalvando] = useState(false);
  const [convite, setConvite] = useState(null);

  const abertos = useMemo(() => (anos ?? []).filter((a) => a.situacao !== "encerrado"), [anos]);
  const ocupacao = useMemo(() => ocupacaoPorTurma(ativas), [ativas]);
  const turma = turmas.find((t) => t.id === turmaId) ?? null;
  const vagas = turma ? vagasDaTurma(turma, ocupacao) : null;
  const alunosDaTurma = ativas.filter((m) => m.turma_id === turmaId);

  const carregarBase = useCallback(async () => {
    try {
      setErro("");
      const [as, es] = await Promise.all([listarAnosLetivos(), listarEstudantesAtivos()]);
      setAnos(as);
      setEstudantes(es);
      setAnoId((atual) => (atual && as.some((a) => a.id === atual) ? atual : as.find((a) => a.situacao !== "encerrado")?.id || ""));
    } catch (e) {
      console.error(e);
      setErro("Não foi possível carregar anos letivos e estudantes.");
      setAnos([]);
    }
  }, []);

  const carregarAno = useCallback(async (id) => {
    if (!id) { setTurmas([]); setAtivas([]); return; }
    try {
      const [ts, ms] = await Promise.all([listarTurmasDoAnoLetivo(id), matriculasAtivasDoAno(id)]);
      setTurmas(ts.filter((t) => t.ativa));
      setAtivas(ms);
    } catch (e) {
      console.error(e);
      setTurmas([]);
      setAtivas([]);
      toast?.(mensagemErroMatricula(e));
    }
  }, [toast]);

  useEffect(() => { carregarBase(); }, [carregarBase]);
  useEffect(() => { setTurmaId(""); carregarAno(anoId); }, [anoId, carregarAno]);

  const matricular = async (e) => {
    e.preventDefault();
    if (!turmaId) { toast?.("Escolha a turma."); return; }
    if (modo === "existente" && !alunoId) { toast?.("Escolha o estudante."); return; }
    if (modo === "novo") {
      const v = validarNovoEstudante(novo);
      if (v) { toast?.(v); return; }
    }
    setSalvando(true);
    try {
      let id = alunoId;
      let token = null;
      if (modo === "novo") {
        const r = await cadastrarEstudante({ ...novo, unidadeId: turma?.unidade?.id ?? null });
        id = r.aluno_id;
        token = r.convite;
        setConvite({ nome: novo.nome.trim(), token });
        setNovo({ nome: "", email: "", cpf: "", telefone: "" });
      }
      try {
        await matricularEstudante({ alunoId: id, turmaId });
        toast?.(modo === "novo" ? "Estudante cadastrado e matriculado ✓" : "Matrícula realizada ✓");
        setAlunoId("");
      } catch (e2) {
        console.error(e2);
        toast?.(modo === "novo"
          ? `Estudante cadastrado, mas a matrícula não foi feita: ${mensagemErroMatricula(e2)}`
          : mensagemErroMatricula(e2));
      }
      await Promise.all([carregarAno(anoId), listarEstudantesAtivos().then(setEstudantes).catch(() => {})]);
      onMatriculado?.();
    } catch (e1) {
      console.error(e1);
      toast?.(mensagemErroMatricula(e1));
    } finally {
      setSalvando(false);
    }
  };

  const copiar = async () => {
    try { await navigator.clipboard.writeText(linkConvite(convite.token)); toast?.("Link do convite copiado ✓"); }
    catch { toast?.("Não foi possível copiar; selecione o link manualmente."); }
  };

  const box = { background: T?.card || "#fff", borderRadius: 14, border: `1px solid ${corLine}`, padding: 16, marginTop: 16 };
  const rotulo = { display: "block", fontSize: 12, fontWeight: 700, color: corMuted, marginBottom: 4 };
  const campo = { width: "100%", padding: "8px 10px", borderRadius: 8, border: `1px solid ${corLine}`, fontSize: 13, boxSizing: "border-box" };
  const botao = (ativo = true, cor = corForest) => ({ display: "inline-flex", alignItems: "center", gap: 6, background: cor, color: "#fff", border: "none", borderRadius: 10, padding: "8px 16px", fontSize: 13, fontWeight: 700, cursor: ativo ? "pointer" : "not-allowed", opacity: ativo ? 1 : 0.6 });
  const aba = (ativo) => ({ background: ativo ? corForest : "none", color: ativo ? "#fff" : corMuted, border: ativo ? "none" : `1px solid ${corLine}`, borderRadius: 999, padding: "4px 12px", fontSize: 12, fontWeight: 700, cursor: "pointer" });

  return (
    <div style={box}>
      <div style={{ fontSize: 15, fontWeight: 800, color: corInk, display: "flex", alignItems: "center", gap: 8, marginBottom: 12 }}>
        <UserPlus size={18} color={corForest} /> Matrícula oficial
      </div>

      {convite && (
        <div role="status" style={{ border: `1px solid ${corForest}`, borderRadius: 10, padding: 12, marginBottom: 12 }}>
          <div style={{ fontWeight: 700, color: corInk }}>Convite de primeiro acesso de {convite.nome}</div>
          <div style={{ fontSize: 12, color: corMuted, margin: "4px 0 8px" }}>
            Válido por 24 horas, uso único. Envie ao estudante (ou ao responsável): ele cria a própria senha. Este link não será mostrado de novo.
          </div>
          <code style={{ display: "block", wordBreak: "break-all", fontSize: 12, background: "#F4F7F5", padding: 8, borderRadius: 8 }}>{linkConvite(convite.token)}</code>
          <button type="button" onClick={copiar} style={{ ...botao(), marginTop: 8 }}>Copiar link</button>{" "}
          <button type="button" onClick={() => setConvite(null)} style={{ ...botao(true, corMuted), marginTop: 8 }}>Já enviei</button>
        </div>
      )}

      {erro ? (
        <div style={{ color: corDanger, fontSize: 13 }}>
          {erro}{" "}
          <button type="button" onClick={carregarBase} style={{ ...aba(false), display: "inline-flex", alignItems: "center", gap: 4 }}><RefreshCw size={12} /> Tentar de novo</button>
        </div>
      ) : anos === null ? (
        <div style={{ display: "flex", alignItems: "center", gap: 8, color: corMuted, fontSize: 13 }}><Loader2 size={16} className="kl-spin" /> Carregando...</div>
      ) : abertos.length === 0 ? (
        <div style={{ color: corMuted, fontSize: 13 }}>Nenhum ano letivo aberto. Crie um em "Ano letivo e turmas".</div>
      ) : (
        <form onSubmit={matricular}>
          <div style={{ display: "grid", gridTemplateColumns: "1fr 1.4fr", gap: 10, marginBottom: 10 }}>
            <div>
              <label style={rotulo} htmlFor="kl-mat-ano">Ano letivo</label>
              <select id="kl-mat-ano" aria-label="Ano letivo da matrícula" style={campo} value={anoId} onChange={(e) => setAnoId(e.target.value)}>
                {abertos.map((a) => <option key={a.id} value={a.id}>{a.nome} · {rotuloOferta(a.oferta)} — {rotuloSituacao(a.situacao)}</option>)}
              </select>
            </div>
            <div>
              <label style={rotulo} htmlFor="kl-mat-turma">Turma</label>
              <select id="kl-mat-turma" aria-label="Turma da matrícula" style={campo} value={turmaId} onChange={(e) => setTurmaId(e.target.value)}>
                <option value="">{turmas.length ? "Selecione..." : "Nenhuma turma ativa neste ano"}</option>
                {turmas.map((t) => {
                  const v = vagasDaTurma(t, ocupacao);
                  return <option key={t.id} value={t.id}>{t.nome} · {t.curso?.nome ?? "Curso"} · {t.unidade?.nome ?? "Unidade"} — {rotuloVagas(v)}</option>;
                })}
              </select>
            </div>
          </div>

          <div style={{ display: "flex", gap: 6, marginBottom: 10 }}>
            <button type="button" onClick={() => setModo("existente")} style={aba(modo === "existente")}>Estudante já cadastrado</button>
            <button type="button" onClick={() => setModo("novo")} style={aba(modo === "novo")}>Novo estudante</button>
          </div>

          {modo === "existente" ? (
            <div style={{ marginBottom: 10 }}>
              <label style={rotulo} htmlFor="kl-mat-aluno">Estudante</label>
              <select id="kl-mat-aluno" aria-label="Estudante da matrícula" style={campo} value={alunoId} onChange={(e) => setAlunoId(e.target.value)}>
                <option value="">{estudantes.length ? "Selecione..." : "Nenhum estudante ativo"}</option>
                {estudantes.map((s) => <option key={s.id} value={s.id}>{s.nome} · {s.email}</option>)}
              </select>
            </div>
          ) : (
            <div style={{ display: "grid", gridTemplateColumns: "1.4fr 1.4fr 1fr 1fr", gap: 10, marginBottom: 10 }}>
              <div>
                <label style={rotulo} htmlFor="kl-est-nome">Nome</label>
                <input id="kl-est-nome" aria-label="Nome do estudante" style={campo} value={novo.nome} onChange={(e) => setNovo({ ...novo, nome: e.target.value })} />
              </div>
              <div>
                <label style={rotulo} htmlFor="kl-est-email">E-mail</label>
                <input id="kl-est-email" aria-label="E-mail do estudante" type="email" style={campo} value={novo.email} onChange={(e) => setNovo({ ...novo, email: e.target.value })} />
              </div>
              <div>
                <label style={rotulo} htmlFor="kl-est-cpf">CPF (opcional)</label>
                <input id="kl-est-cpf" aria-label="CPF do estudante" inputMode="numeric" style={campo} value={novo.cpf} onChange={(e) => setNovo({ ...novo, cpf: e.target.value })} />
              </div>
              <div>
                <label style={rotulo} htmlFor="kl-est-tel">Telefone (opcional)</label>
                <input id="kl-est-tel" aria-label="Telefone do estudante" style={campo} value={novo.telefone} onChange={(e) => setNovo({ ...novo, telefone: e.target.value })} />
              </div>
            </div>
          )}

          <div style={{ display: "flex", alignItems: "center", gap: 10, flexWrap: "wrap" }}>
            <button type="submit" disabled={salvando || vagas?.lotada} style={botao(!salvando && !vagas?.lotada)}>
              {salvando ? "Matriculando..." : modo === "novo" ? "Cadastrar e matricular" : "Matricular"}
            </button>
            {vagas && <span style={{ fontSize: 12, color: vagas.lotada ? corDanger : corMuted }} aria-label="Vagas da turma">{rotuloVagas(vagas)}</span>}
          </div>
        </form>
      )}

      {turma && (
        <div style={{ marginTop: 14 }}>
          <div style={{ fontSize: 13, fontWeight: 800, color: corInk, marginBottom: 6 }}>Matriculados em {turma.nome}</div>
          {alunosDaTurma.length === 0 ? (
            <div style={{ color: corMuted, fontSize: 13 }}>Nenhum estudante matriculado nesta turma.</div>
          ) : (
            <div aria-label="Estudantes matriculados na turma" style={{ display: "flex", flexDirection: "column", gap: 4 }}>
              {alunosDaTurma.map((m) => (
                <div key={m.id} style={{ display: "flex", justifyContent: "space-between", fontSize: 13, color: corInk, border: `1px solid ${corLine}`, borderRadius: 8, padding: "6px 10px" }}>
                  <span>{m.aluno?.nome ?? "Estudante"}</span>
                  <span style={{ color: corMuted }}>{m.aluno?.auth_user_id ? "acesso ativo" : "aguardando primeiro acesso"}</span>
                </div>
              ))}
            </div>
          )}
        </div>
      )}
    </div>
  );
}
