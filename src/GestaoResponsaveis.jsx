import React, { useCallback, useEffect, useMemo, useState } from "react";
import { Users, RefreshCw, Plus, KeyRound, Link2, Ban, Pencil } from "lucide-react";
import {
  criarResponsavel, reemitirConvite, listarResponsaveis, listarAlunosDaEscola, listarVinculos,
  criarVinculo, atualizarVinculo, revogarVinculo,
} from "./lib/apiResponsaveis";
import {
  PARENTESCOS, rotuloParentesco, validarResponsavel, validarVinculo, validarRevogacao,
  mensagemErroVinculo, linkConvite, formatarData, erroSeguro,
} from "./lib/vinculos";

// SC-008 (PKG-1). A tela só orienta: perfil do responsável, escola, duplicidade,
// parentesco e histórico de revogação são decididos no banco (migration 054).
// O convite aparece UMA vez, após a emissão; depois disso só o hash existe.
export default function GestaoResponsaveis({ T, toast }) {
  const corLine = T?.line || "#DDE5E1";
  const corMuted = T?.muted || "#5C6E67";
  const corInk = T?.ink || "#10201A";
  const corForest = T?.forest || "#17604A";
  const corDanger = T?.danger || "#C24A3F";

  const [responsaveis, setResponsaveis] = useState(null);
  const [alunos, setAlunos] = useState([]);
  const [vinculos, setVinculos] = useState(null);
  const [erro, setErro] = useState("");
  const [salvando, setSalvando] = useState("");
  const [convite, setConvite] = useState(null); // { nome, token }
  const [novo, setNovo] = useState({ nome: "", email: "", cpf: "", telefone: "" });
  const [novoVinculo, setNovoVinculo] = useState({ responsavelId: "", alunoId: "", parentesco: "", principal: false, autorizadoRetirar: false });
  const [edicao, setEdicao] = useState(null);
  const [revogando, setRevogando] = useState(null);

  const porId = useMemo(() => ({
    responsavel: Object.fromEntries((responsaveis ?? []).map((r) => [r.id, r])),
    aluno: Object.fromEntries(alunos.map((a) => [a.id, a])),
  }), [responsaveis, alunos]);

  const carregar = useCallback(async () => {
    try {
      setErro("");
      const [rs, as, vs] = await Promise.all([listarResponsaveis(), listarAlunosDaEscola(), listarVinculos()]);
      setResponsaveis(rs);
      setAlunos(as);
      setVinculos(vs);
    } catch (e) {
      console.error(erroSeguro(e));
      setErro("Não foi possível carregar os responsáveis.");
      setResponsaveis([]);
      setVinculos([]);
    }
  }, []);

  useEffect(() => { carregar(); }, [carregar]);

  const executar = async (chave, validacao, acao, sucesso) => {
    if (validacao) { toast?.(validacao); return false; }
    setSalvando(chave);
    try {
      await acao();
      toast?.(sucesso);
      return true;
    } catch (e) {
      console.error(erroSeguro(e));
      toast?.(mensagemErroVinculo(e));
      return false;
    } finally {
      setSalvando("");
    }
  };

  const salvarResponsavel = async (e) => {
    e.preventDefault();
    let resultado = null;
    const ok = await executar("responsavel", validarResponsavel(novo), async () => { resultado = await criarResponsavel(novo); },
      "Responsável cadastrado ✓");
    if (ok && resultado) {
      setConvite({ nome: novo.nome, token: resultado.convite });
      setNovo({ nome: "", email: "", cpf: "", telefone: "" });
      await carregar();
    }
  };

  const reemitir = async (r) => {
    if (!window.confirm(`Emitir novo convite para ${r.nome}? O convite anterior deixa de valer.`)) return;
    let token = null;
    const ok = await executar(`convite-${r.id}`, null, async () => { token = await reemitirConvite(r.id); }, "Convite reemitido ✓");
    if (ok && token) setConvite({ nome: r.nome, token });
  };

  const salvarVinculo = async (e) => {
    e.preventDefault();
    const ok = await executar("vinculo", validarVinculo(novoVinculo), () => criarVinculo(novoVinculo), "Vínculo criado ✓");
    if (ok) {
      setNovoVinculo({ responsavelId: novoVinculo.responsavelId, alunoId: "", parentesco: "", principal: false, autorizadoRetirar: false });
      await carregar();
    }
  };

  const salvarEdicao = async (e) => {
    e.preventDefault();
    const ok = await executar("editar", validarVinculo({ responsavelId: edicao.responsavel_id, alunoId: edicao.aluno_id, parentesco: edicao.parentesco }),
      () => atualizarVinculo({ vinculoId: edicao.id, parentesco: edicao.parentesco, principal: edicao.principal, autorizadoRetirar: edicao.autorizado_retirar }),
      "Vínculo atualizado ✓");
    if (ok) { setEdicao(null); await carregar(); }
  };

  const confirmarRevogacao = async (e) => {
    e.preventDefault();
    const ok = await executar("revogar", validarRevogacao(revogando.motivo), () => revogarVinculo(revogando.vinculo.id, revogando.motivo),
      "Vínculo revogado ✓");
    if (ok) { setRevogando(null); await carregar(); }
  };

  const copiar = async () => {
    try {
      await navigator.clipboard.writeText(linkConvite(convite.token));
      toast?.("Link do convite copiado ✓");
    } catch {
      toast?.("Copie o link manualmente.");
    }
  };

  const input = { padding: "8px 12px", borderRadius: 10, border: "1px solid " + corLine, fontSize: 13, width: "100%", boxSizing: "border-box" };
  const rotulo = { fontSize: 12, fontWeight: 600, color: corMuted, display: "block", marginBottom: 4 };
  const botao = (cor = corForest) => ({ padding: "8px 14px", borderRadius: 10, border: "none", background: cor, color: "#fff", fontWeight: 700, fontSize: 13, cursor: "pointer" });
  const card = { background: "#fff", border: "1px solid " + corLine, borderRadius: 14, padding: 16 };

  const ativos = (vinculos ?? []).filter((v) => v.ativo);
  const revogados = (vinculos ?? []).filter((v) => !v.ativo);

  if (responsaveis === null || vinculos === null) {
    return (
      <div style={{ display: "flex", alignItems: "center", gap: 8, color: corMuted, fontSize: 13, padding: 24 }}>
        <RefreshCw className="kl-spin" size={16} /> Carregando responsáveis...
      </div>
    );
  }

  return (
    <div className="kl-fade" style={{ display: "flex", flexDirection: "column", gap: 16 }}>
      {erro && (
        <div style={{ ...card, color: corDanger, fontWeight: 600 }}>
          {erro} <button onClick={carregar} style={{ ...botao(), marginLeft: 8 }}>Tentar de novo</button>
        </div>
      )}

      {convite && (
        <div style={{ ...card, borderColor: corForest }} role="status">
          <div style={{ fontWeight: 700, color: corInk }}>Convite de {convite.nome}</div>
          <div style={{ fontSize: 12, color: corMuted, margin: "4px 0 8px" }}>
            Válido por 24 horas, uso único. Envie ao responsável: ele cria a própria senha e fica ligado só aos alunos vinculados. Este link não será mostrado de novo.
            O código fica depois do "#" do link: o navegador não o envia ao servidor nem o registra em logs de acesso.
          </div>
          <code style={{ display: "block", wordBreak: "break-all", fontSize: 12, background: "#F4F7F5", padding: 8, borderRadius: 8 }}>{linkConvite(convite.token)}</code>
          <button onClick={copiar} style={{ ...botao(), marginTop: 8 }}>Copiar link</button>{" "}
          <button onClick={() => setConvite(null)} style={{ ...botao(corMuted), marginTop: 8 }}>Já enviei</button>
        </div>
      )}

      <div style={{ display: "grid", gridTemplateColumns: "repeat(auto-fit, minmax(300px, 1fr))", gap: 16 }}>
        <form onSubmit={salvarResponsavel} style={card}>
          <div style={{ fontWeight: 700, color: corInk, display: "flex", gap: 6, alignItems: "center" }}><Users size={16} /> Cadastrar responsável</div>
          <div style={{ display: "grid", gap: 8, marginTop: 10 }}>
            <label><span style={rotulo}>Nome</span><input style={input} value={novo.nome} onChange={(e) => setNovo({ ...novo, nome: e.target.value })} autoComplete="off" /></label>
            <label><span style={rotulo}>E-mail (login do responsável)</span><input style={input} type="email" value={novo.email} onChange={(e) => setNovo({ ...novo, email: e.target.value })} autoComplete="off" /></label>
            <label><span style={rotulo}>CPF (opcional)</span><input style={input} value={novo.cpf} onChange={(e) => setNovo({ ...novo, cpf: e.target.value })} autoComplete="off" /></label>
            <label><span style={rotulo}>Telefone (opcional)</span><input style={input} value={novo.telefone} onChange={(e) => setNovo({ ...novo, telefone: e.target.value })} autoComplete="off" /></label>
            <button type="submit" disabled={salvando === "responsavel"} style={botao()}><Plus size={14} style={{ verticalAlign: -2 }} /> {salvando === "responsavel" ? "Salvando..." : "Cadastrar e gerar convite"}</button>
          </div>
        </form>

        <form onSubmit={salvarVinculo} style={card}>
          <div style={{ fontWeight: 700, color: corInk, display: "flex", gap: 6, alignItems: "center" }}><Link2 size={16} /> Vincular responsável a aluno</div>
          <div style={{ display: "grid", gap: 8, marginTop: 10 }}>
            <label><span style={rotulo}>Responsável</span>
              <select style={input} value={novoVinculo.responsavelId} onChange={(e) => setNovoVinculo({ ...novoVinculo, responsavelId: e.target.value })}>
                <option value="">Selecione</option>
                {responsaveis.filter((r) => r.ativo).map((r) => <option key={r.id} value={r.id}>{r.nome}</option>)}
              </select>
            </label>
            <label><span style={rotulo}>Aluno</span>
              <select style={input} value={novoVinculo.alunoId} onChange={(e) => setNovoVinculo({ ...novoVinculo, alunoId: e.target.value })}>
                <option value="">Selecione</option>
                {alunos.filter((a) => a.ativo).map((a) => <option key={a.id} value={a.id}>{a.nome}</option>)}
              </select>
            </label>
            <label><span style={rotulo}>Parentesco</span>
              <select style={input} value={novoVinculo.parentesco} onChange={(e) => setNovoVinculo({ ...novoVinculo, parentesco: e.target.value })}>
                <option value="">Selecione</option>
                {PARENTESCOS.map((p) => <option key={p.id} value={p.id}>{p.rotulo}</option>)}
              </select>
            </label>
            <label style={{ fontSize: 13, color: corInk }}><input type="checkbox" checked={novoVinculo.principal} onChange={(e) => setNovoVinculo({ ...novoVinculo, principal: e.target.checked })} /> Responsável principal</label>
            <label style={{ fontSize: 13, color: corInk }}><input type="checkbox" checked={novoVinculo.autorizadoRetirar} onChange={(e) => setNovoVinculo({ ...novoVinculo, autorizadoRetirar: e.target.checked })} /> Autorizado a retirar o aluno</label>
            <button type="submit" disabled={salvando === "vinculo"} style={botao()}>{salvando === "vinculo" ? "Salvando..." : "Criar vínculo"}</button>
          </div>
        </form>
      </div>

      <div style={card}>
        <div style={{ fontWeight: 700, color: corInk }}>Vínculos ativos ({ativos.length})</div>
        {ativos.length === 0 ? (
          <div style={{ fontSize: 13, color: corMuted, marginTop: 6 }}>Nenhum vínculo ativo nesta escola.</div>
        ) : (
          <div style={{ display: "flex", flexDirection: "column", gap: 8, marginTop: 10 }}>
            {ativos.map((v) => (
              <div key={v.id} style={{ border: "1px solid " + corLine, borderRadius: 10, padding: 10 }}>
                {edicao?.id === v.id ? (
                  <form onSubmit={salvarEdicao} style={{ display: "flex", flexWrap: "wrap", gap: 8, alignItems: "center" }}>
                    <select style={{ ...input, width: 160 }} value={edicao.parentesco} onChange={(e) => setEdicao({ ...edicao, parentesco: e.target.value })}>
                      {PARENTESCOS.map((p) => <option key={p.id} value={p.id}>{p.rotulo}</option>)}
                    </select>
                    <label style={{ fontSize: 12 }}><input type="checkbox" checked={!!edicao.principal} onChange={(e) => setEdicao({ ...edicao, principal: e.target.checked })} /> Principal</label>
                    <label style={{ fontSize: 12 }}><input type="checkbox" checked={!!edicao.autorizado_retirar} onChange={(e) => setEdicao({ ...edicao, autorizado_retirar: e.target.checked })} /> Retira</label>
                    <button type="submit" style={botao()}>Salvar</button>
                    <button type="button" onClick={() => setEdicao(null)} style={botao(corMuted)}>Cancelar</button>
                  </form>
                ) : (
                  <div style={{ display: "flex", flexWrap: "wrap", gap: 8, alignItems: "center", justifyContent: "space-between" }}>
                    <div style={{ fontSize: 13, color: corInk }}>
                      <strong>{porId.responsavel[v.responsavel_id]?.nome ?? "Responsável"}</strong> · {rotuloParentesco(v.parentesco)}
                      {v.principal && <span style={{ marginLeft: 6, fontSize: 11, background: "#E6F2EC", color: corForest, borderRadius: 999, padding: "2px 8px" }}>principal</span>}
                      {v.autorizado_retirar && <span style={{ marginLeft: 6, fontSize: 11, background: "#FFF4E0", color: "#8A5A00", borderRadius: 999, padding: "2px 8px" }}>autorizado a retirar</span>}
                      <div style={{ fontSize: 12, color: corMuted }}>Aluno: {porId.aluno[v.aluno_id]?.nome ?? "—"} · desde {formatarData(v.created_at)}</div>
                    </div>
                    <div style={{ display: "flex", gap: 6 }}>
                      <button onClick={() => setEdicao({ ...v })} style={botao(corMuted)}><Pencil size={13} style={{ verticalAlign: -2 }} /> Editar</button>
                      <button onClick={() => setRevogando({ vinculo: v, motivo: "" })} style={botao(corDanger)}><Ban size={13} style={{ verticalAlign: -2 }} /> Revogar</button>
                    </div>
                  </div>
                )}
                {revogando?.vinculo.id === v.id && (
                  <form onSubmit={confirmarRevogacao} style={{ marginTop: 8, display: "flex", gap: 8, flexWrap: "wrap" }}>
                    <input style={{ ...input, flex: 1, minWidth: 220 }} placeholder="Motivo da revogação (fica no histórico)" value={revogando.motivo}
                      onChange={(e) => setRevogando({ ...revogando, motivo: e.target.value })} />
                    <button type="submit" style={botao(corDanger)}>Confirmar revogação</button>
                    <button type="button" onClick={() => setRevogando(null)} style={botao(corMuted)}>Cancelar</button>
                  </form>
                )}
              </div>
            ))}
          </div>
        )}
      </div>

      <div style={card}>
        <div style={{ fontWeight: 700, color: corInk }}>Responsáveis cadastrados ({responsaveis.length})</div>
        <div style={{ display: "flex", flexDirection: "column", gap: 6, marginTop: 10 }}>
          {responsaveis.map((r) => (
            <div key={r.id} style={{ display: "flex", flexWrap: "wrap", gap: 8, alignItems: "center", justifyContent: "space-between", fontSize: 13 }}>
              <span style={{ color: corInk }}>
                {r.nome} <span style={{ color: corMuted }}>· {r.email}</span>{" "}
                <span style={{ fontSize: 11, borderRadius: 999, padding: "2px 8px", background: !r.ativo ? "#F2E3E1" : r.auth_user_id ? "#E6F2EC" : "#EEF1F0", color: !r.ativo ? corDanger : r.auth_user_id ? corForest : corMuted }}>
                  {!r.ativo ? "inativo" : r.auth_user_id ? "acesso ativo" : "aguardando convite"}
                </span>
              </span>
              {r.ativo && !r.auth_user_id && (
                <button onClick={() => reemitir(r)} disabled={salvando === `convite-${r.id}`} style={botao(corMuted)}><KeyRound size={13} style={{ verticalAlign: -2 }} /> Novo convite</button>
              )}
            </div>
          ))}
        </div>
      </div>

      {revogados.length > 0 && (
        <div style={card}>
          <div style={{ fontWeight: 700, color: corInk }}>Histórico de revogações ({revogados.length})</div>
          <div style={{ fontSize: 12, color: corMuted, marginTop: 4 }}>Vínculos revogados ficam para consulta e não podem ser editados.</div>
          <div style={{ display: "flex", flexDirection: "column", gap: 6, marginTop: 10 }}>
            {revogados.map((v) => (
              <div key={v.id} style={{ fontSize: 13, color: corInk }}>
                <strong>{porId.responsavel[v.responsavel_id]?.nome ?? "Responsável"}</strong> · {rotuloParentesco(v.parentesco)} · aluno {porId.aluno[v.aluno_id]?.nome ?? "—"}
                <div style={{ fontSize: 12, color: corMuted }}>
                  revogado em {formatarData(v.revogado_em)} por {porId.responsavel[v.revogado_por]?.nome ?? "gestão"} · motivo: “{v.revogado_motivo}”
                </div>
              </div>
            ))}
          </div>
        </div>
      )}
    </div>
  );
}
