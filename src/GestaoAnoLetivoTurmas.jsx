import React, { useCallback, useEffect, useMemo, useState } from "react";
import { CalendarRange, Users, RefreshCw, Loader2, Plus } from "lucide-react";
import {
  listarAnosLetivos, listarPeriodosLetivos, criarAnoLetivo, criarPeriodoLetivo,
  alterarSituacaoAnoLetivo, listarTurmasDoAnoLetivo, criarTurma, listarCursos, listarUnidades,
  corrigirAnoLetivo, corrigirPeriodoLetivo,
} from "./lib/api";
import {
  OFERTAS, rotuloOferta, podeCorrigir,
  REGIMES, regimeInfo, rotuloSituacao, proximaSituacao, proximaOrdem, nomeSugeridoPeriodo,
  formatarData, validarAnoLetivo, validarPeriodo, validarTurma, mensagemErroAnoLetivo,
} from "./lib/anoLetivo";

// SC-005 + criação oficial de turmas (PR-PILOT-01). A tela só orienta: a escola,
// as datas, a sobreposição, a ordem dos períodos e o vínculo da turma são
// validados no banco (migration 053). Criar turma não dá acesso a professor:
// isso continua em Configurações → Atribuição professor ↔ turma ↔ disciplina.
export default function GestaoAnoLetivoTurmas({ T, toast }) {
  const corLine = T?.line || "#DDE5E1";
  const corMuted = T?.muted || "#5C6E67";
  const corInk = T?.ink || "#10201A";
  const corForest = T?.forest || "#17604A";
  const corDanger = T?.danger || "#C24A3F";

  const [anos, setAnos] = useState(null);
  const [erroAnos, setErroAnos] = useState("");
  const [anoId, setAnoId] = useState("");
  const [periodos, setPeriodos] = useState([]);
  const [turmas, setTurmas] = useState(null);
  const [cursos, setCursos] = useState([]);
  const [unidades, setUnidades] = useState([]);
  const [salvando, setSalvando] = useState("");

  const [novoAno, setNovoAno] = useState({ nome: "", dataInicio: "", dataFim: "", regime: "bimestral", oferta: "regular" });
  const [edicaoAno, setEdicaoAno] = useState(null);
  const [edicaoPeriodo, setEdicaoPeriodo] = useState(null);
  const [novoPeriodo, setNovoPeriodo] = useState({ nome: "", dataInicio: "", dataFim: "" });
  const [novaTurma, setNovaTurma] = useState({ nome: "", cursoId: "", unidadeId: "", maxAlunos: "" });

  const ano = useMemo(() => (anos ?? []).find((a) => a.id === anoId) ?? null, [anos, anoId]);
  const ordem = ano ? proximaOrdem(periodos, ano.regime) : null;
  const encerrado = ano?.situacao === "encerrado";

  const carregarAnos = useCallback(async (selecionar) => {
    try {
      setErroAnos("");
      const lista = await listarAnosLetivos();
      setAnos(lista);
      setAnoId((atual) => selecionar || (lista.some((a) => a.id === atual) ? atual : lista[0]?.id || ""));
    } catch (e) {
      console.error(e);
      setErroAnos("Não foi possível carregar os anos letivos.");
      setAnos([]);
    }
  }, []);

  const carregarDoAno = useCallback(async (id) => {
    if (!id) { setPeriodos([]); setTurmas([]); return; }
    setTurmas(null);
    try {
      const [ps, ts] = await Promise.all([listarPeriodosLetivos(id), listarTurmasDoAnoLetivo(id)]);
      setPeriodos(ps);
      setTurmas(ts);
    } catch (e) {
      console.error(e);
      setPeriodos([]);
      setTurmas([]);
      toast?.(mensagemErroAnoLetivo(e));
    }
  }, [toast]);

  useEffect(() => { carregarAnos(); }, [carregarAnos]);
  useEffect(() => { carregarDoAno(anoId); setEdicaoAno(null); setEdicaoPeriodo(null); }, [anoId, carregarDoAno]);
  useEffect(() => {
    Promise.all([listarCursos(), listarUnidades()])
      .then(([cs, us]) => { setCursos(cs); setUnidades(us.filter((u) => u.ativo)); })
      .catch((e) => { console.error(e); setCursos([]); setUnidades([]); });
  }, []);
  // Sugere o nome do próximo período conforme o regime ("3º bimestre").
  useEffect(() => {
    setNovoPeriodo({ nome: ano && ordem ? nomeSugeridoPeriodo(ordem, ano.regime) : "", dataInicio: "", dataFim: "" });
  }, [ano, ordem]);

  const executar = async (chave, validacao, acao, sucesso) => {
    if (validacao) { toast?.(validacao); return false; }
    setSalvando(chave);
    try {
      await acao();
      toast?.(sucesso);
      return true;
    } catch (e) {
      console.error(e);
      toast?.(mensagemErroAnoLetivo(e));
      return false;
    } finally {
      setSalvando("");
    }
  };

  const salvarAno = async (e) => {
    e.preventDefault();
    let id = null;
    const ok = await executar("ano", validarAnoLetivo(novoAno), async () => { id = await criarAnoLetivo(novoAno); }, "Ano letivo criado ✓");
    if (ok) { setNovoAno({ nome: "", dataInicio: "", dataFim: "", regime: "bimestral", oferta: novoAno.oferta }); await carregarAnos(id); }
  };

  // Correções (só em planejamento; o banco revalida e recusa fora disso).
  const abrirCorrecaoAno = () => setEdicaoAno({
    nome: ano.nome, dataInicio: ano.data_inicio, dataFim: ano.data_fim, regime: ano.regime, oferta: ano.oferta,
  });
  const salvarCorrecaoAno = async (e) => {
    e.preventDefault();
    const ok = await executar("corrigir-ano", validarAnoLetivo(edicaoAno),
      () => corrigirAnoLetivo({ ...edicaoAno, anoLetivoId: anoId }), "Ano letivo corrigido ✓");
    if (ok) { setEdicaoAno(null); await carregarAnos(anoId); }
  };
  const salvarCorrecaoPeriodo = async (e) => {
    e.preventDefault();
    const dados = { ...edicaoPeriodo, ordem: edicaoPeriodo.ordem };
    const ok = await executar("corrigir-periodo", validarPeriodo(dados, ano),
      () => corrigirPeriodoLetivo({ periodoId: edicaoPeriodo.id, nome: edicaoPeriodo.nome, dataInicio: edicaoPeriodo.dataInicio, dataFim: edicaoPeriodo.dataFim }),
      "Período corrigido ✓");
    if (ok) { setEdicaoPeriodo(null); await carregarDoAno(anoId); }
  };

  const salvarPeriodo = async (e) => {
    e.preventDefault();
    const dados = { ...novoPeriodo, ordem, anoLetivoId: anoId };
    const ok = await executar("periodo", validarPeriodo(dados, ano), () => criarPeriodoLetivo(dados), "Período criado ✓");
    if (ok) await carregarDoAno(anoId);
  };

  const avancarSituacao = async () => {
    const proxima = proximaSituacao(ano?.situacao);
    if (!proxima) return;
    if (proxima === "encerrado" && !window.confirm(`Encerrar ${ano.nome}? Ano encerrado fica só para consulta: sem novos períodos nem novas turmas.`)) return;
    const ok = await executar("situacao", null, () => alterarSituacaoAnoLetivo(anoId, proxima), `Ano letivo ${rotuloSituacao(proxima).toLowerCase()} ✓`);
    if (ok) await carregarAnos(anoId);
  };

  const salvarTurma = async (e) => {
    e.preventDefault();
    const ok = await executar("turma", validarTurma(novaTurma),
      () => criarTurma({ ...novaTurma, anoLetivoId: anoId }), "Turma criada ✓");
    if (ok) { setNovaTurma({ nome: "", cursoId: novaTurma.cursoId, unidadeId: novaTurma.unidadeId, maxAlunos: "" }); await carregarDoAno(anoId); }
  };

  const box = { background: T?.card || "#fff", borderRadius: 14, border: `1px solid ${corLine}`, padding: 16, marginTop: 16 };
  const titulo = { fontSize: 15, fontWeight: 800, color: corInk, display: "flex", alignItems: "center", gap: 8, marginBottom: 12 };
  const rotulo = { display: "block", fontSize: 12, fontWeight: 700, color: corMuted, marginBottom: 4 };
  const campo = { width: "100%", padding: "8px 10px", borderRadius: 8, border: `1px solid ${corLine}`, fontSize: 13, boxSizing: "border-box" };
  const botao = (ativo) => ({ display: "inline-flex", alignItems: "center", gap: 6, background: corForest, color: "#fff", border: "none", borderRadius: 10, padding: "8px 16px", fontSize: 13, fontWeight: 700, cursor: ativo ? "pointer" : "not-allowed", opacity: ativo ? 1 : 0.6 });
  const linha = { display: "flex", justifyContent: "space-between", alignItems: "center", gap: 8, padding: "8px 12px", border: `1px solid ${corLine}`, borderRadius: 10, flexWrap: "wrap", fontSize: 13, color: corInk };

  return (
    <div>
      <div style={box}>
        <div style={titulo}><CalendarRange size={18} color={corForest} /> Ano letivo e períodos</div>

        {erroAnos ? (
          <div>
            <div style={{ color: corDanger, fontSize: 13, marginBottom: 8 }}>{erroAnos}</div>
            <button onClick={() => carregarAnos()} style={{ display: "inline-flex", alignItems: "center", gap: 6, border: `1px solid ${corLine}`, background: "none", borderRadius: 999, padding: "6px 14px", fontSize: 13, fontWeight: 700, cursor: "pointer", color: corInk }}>
              <RefreshCw size={14} /> Tentar de novo
            </button>
          </div>
        ) : anos === null ? (
          <div style={{ display: "flex", alignItems: "center", gap: 8, color: corMuted, fontSize: 13 }}>
            <Loader2 size={16} className="kl-spin" /> Carregando anos letivos...
          </div>
        ) : anos.length === 0 ? (
          <div style={{ color: corMuted, fontSize: 13, marginBottom: 12 }}>Nenhum ano letivo cadastrado. Crie o primeiro abaixo.</div>
        ) : (
          <div style={{ display: "grid", gridTemplateColumns: "1fr auto", gap: 10, alignItems: "end", marginBottom: 12 }}>
            <div>
              <label style={rotulo} htmlFor="kl-ano-letivo">Ano letivo</label>
              <select id="kl-ano-letivo" aria-label="Ano letivo" style={campo} value={anoId} onChange={(e) => setAnoId(e.target.value)}>
                {anos.map((a) => (
                  <option key={a.id} value={a.id}>{a.nome} · {rotuloOferta(a.oferta)} — {rotuloSituacao(a.situacao)}</option>
                ))}
              </select>
            </div>
            {ano && proximaSituacao(ano.situacao) && (
              <button onClick={avancarSituacao} disabled={salvando === "situacao"}
                style={{ ...botao(salvando !== "situacao"), background: proximaSituacao(ano.situacao) === "encerrado" ? corDanger : corForest }}>
                {proximaSituacao(ano.situacao) === "encerrado" ? "Encerrar ano letivo" : "Iniciar ano letivo"}
              </button>
            )}
          </div>
        )}

        {ano && (
          <div style={{ marginBottom: 16 }}>
            <div style={{ fontSize: 12, color: corMuted, marginBottom: 8 }}>
              {rotuloOferta(ano.oferta)} · {formatarData(ano.data_inicio)} a {formatarData(ano.data_fim)} · {regimeInfo(ano.regime)?.rotulo ?? ano.regime} · {rotuloSituacao(ano.situacao)}
              {podeCorrigir(ano) && !edicaoAno && (
                <button type="button" onClick={abrirCorrecaoAno} style={{ marginLeft: 8, background: "none", border: `1px solid ${corLine}`, borderRadius: 999, padding: "2px 10px", fontSize: 12, fontWeight: 700, color: corForest, cursor: "pointer" }}>
                  Corrigir ano letivo
                </button>
              )}
            </div>
            {edicaoAno && (
              <form onSubmit={salvarCorrecaoAno} style={{ display: "grid", gridTemplateColumns: "1.2fr 1fr 1fr 1fr 1fr", gap: 10, alignItems: "end", marginBottom: 12, padding: 10, border: `1px dashed ${corLine}`, borderRadius: 10 }}>
                <div>
                  <label style={rotulo} htmlFor="kl-corr-ano-nome">Nome</label>
                  <input id="kl-corr-ano-nome" aria-label="Corrigir nome do ano letivo" style={campo} value={edicaoAno.nome} onChange={(e) => setEdicaoAno({ ...edicaoAno, nome: e.target.value })} />
                </div>
                <div>
                  <label style={rotulo} htmlFor="kl-corr-ano-inicio">Início</label>
                  <input id="kl-corr-ano-inicio" aria-label="Corrigir início do ano letivo" type="date" style={campo} value={edicaoAno.dataInicio} onChange={(e) => setEdicaoAno({ ...edicaoAno, dataInicio: e.target.value })} />
                </div>
                <div>
                  <label style={rotulo} htmlFor="kl-corr-ano-fim">Término</label>
                  <input id="kl-corr-ano-fim" aria-label="Corrigir término do ano letivo" type="date" style={campo} value={edicaoAno.dataFim} onChange={(e) => setEdicaoAno({ ...edicaoAno, dataFim: e.target.value })} />
                </div>
                <div>
                  <label style={rotulo} htmlFor="kl-corr-ano-regime">Divisão</label>
                  <select id="kl-corr-ano-regime" aria-label="Corrigir divisão do ano letivo" style={campo} value={edicaoAno.regime} onChange={(e) => setEdicaoAno({ ...edicaoAno, regime: e.target.value })}>
                    {REGIMES.map((r) => <option key={r.id} value={r.id}>{r.rotulo}</option>)}
                  </select>
                </div>
                <div>
                  <label style={rotulo} htmlFor="kl-corr-ano-oferta">Oferta</label>
                  <select id="kl-corr-ano-oferta" aria-label="Corrigir oferta do ano letivo" style={campo} value={edicaoAno.oferta} onChange={(e) => setEdicaoAno({ ...edicaoAno, oferta: e.target.value })}>
                    {OFERTAS.map((o) => <option key={o.id} value={o.id}>{o.rotulo}</option>)}
                  </select>
                </div>
                <div style={{ gridColumn: "1 / -1", display: "flex", gap: 8 }}>
                  <button type="submit" disabled={salvando === "corrigir-ano"} style={botao(salvando !== "corrigir-ano")}>
                    {salvando === "corrigir-ano" ? "Salvando..." : "Salvar correção do ano"}
                  </button>
                  <button type="button" onClick={() => setEdicaoAno(null)} style={{ background: "none", border: `1px solid ${corLine}`, borderRadius: 10, padding: "8px 14px", fontSize: 13, fontWeight: 700, color: corInk, cursor: "pointer" }}>
                    Cancelar
                  </button>
                </div>
              </form>
            )}
            {periodos.length === 0 ? (
              <div style={{ color: corMuted, fontSize: 13 }}>Nenhum período cadastrado neste ano letivo.</div>
            ) : (
              <div style={{ display: "flex", flexDirection: "column", gap: 6 }} aria-label="Períodos do ano letivo">
                {periodos.map((p) => (edicaoPeriodo?.id === p.id ? (
                  <form key={p.id} onSubmit={salvarCorrecaoPeriodo} style={{ ...linha, display: "grid", gridTemplateColumns: "1.4fr 1fr 1fr auto auto", alignItems: "end" }}>
                    <div>
                      <label style={rotulo} htmlFor="kl-corr-per-nome">Período {p.ordem}</label>
                      <input id="kl-corr-per-nome" aria-label="Corrigir nome do período" style={campo} value={edicaoPeriodo.nome} onChange={(e) => setEdicaoPeriodo({ ...edicaoPeriodo, nome: e.target.value })} />
                    </div>
                    <div>
                      <label style={rotulo} htmlFor="kl-corr-per-inicio">Início</label>
                      <input id="kl-corr-per-inicio" aria-label="Corrigir início do período" type="date" min={ano.data_inicio} max={ano.data_fim} style={campo} value={edicaoPeriodo.dataInicio} onChange={(e) => setEdicaoPeriodo({ ...edicaoPeriodo, dataInicio: e.target.value })} />
                    </div>
                    <div>
                      <label style={rotulo} htmlFor="kl-corr-per-fim">Término</label>
                      <input id="kl-corr-per-fim" aria-label="Corrigir término do período" type="date" min={ano.data_inicio} max={ano.data_fim} style={campo} value={edicaoPeriodo.dataFim} onChange={(e) => setEdicaoPeriodo({ ...edicaoPeriodo, dataFim: e.target.value })} />
                    </div>
                    <button type="submit" disabled={salvando === "corrigir-periodo"} style={botao(salvando !== "corrigir-periodo")}>
                      {salvando === "corrigir-periodo" ? "Salvando..." : "Salvar correção do período"}
                    </button>
                    <button type="button" onClick={() => setEdicaoPeriodo(null)} style={{ background: "none", border: `1px solid ${corLine}`, borderRadius: 10, padding: "8px 14px", fontSize: 13, fontWeight: 700, color: corInk, cursor: "pointer" }}>
                      Cancelar
                    </button>
                  </form>
                ) : (
                  <div key={p.id} style={linha}>
                    <strong>{p.ordem}. {p.nome}</strong>
                    <span style={{ color: corMuted, display: "flex", alignItems: "center", gap: 8 }}>
                      {formatarData(p.data_inicio)} a {formatarData(p.data_fim)}
                      {podeCorrigir(ano) && (
                        <button type="button" aria-label={`Corrigir ${p.nome}`}
                          onClick={() => setEdicaoPeriodo({ id: p.id, ordem: p.ordem, nome: p.nome, dataInicio: p.data_inicio, dataFim: p.data_fim })}
                          style={{ background: "none", border: `1px solid ${corLine}`, borderRadius: 999, padding: "2px 10px", fontSize: 12, fontWeight: 700, color: corForest, cursor: "pointer" }}>
                          Corrigir
                        </button>
                      )}
                    </span>
                  </div>
                )))}
              </div>
            )}
            {encerrado ? (
              <div style={{ marginTop: 10, fontSize: 12, color: corMuted }}>Ano encerrado: disponível apenas para consulta.</div>
            ) : ordem ? (
              <form onSubmit={salvarPeriodo} style={{ display: "grid", gridTemplateColumns: "1.4fr 1fr 1fr auto", gap: 10, alignItems: "end", marginTop: 12 }}>
                <div>
                  <label style={rotulo} htmlFor="kl-periodo-nome">Período {ordem}</label>
                  <input id="kl-periodo-nome" aria-label="Nome do período" style={campo} value={novoPeriodo.nome} onChange={(e) => setNovoPeriodo({ ...novoPeriodo, nome: e.target.value })} />
                </div>
                <div>
                  <label style={rotulo} htmlFor="kl-periodo-inicio">Início</label>
                  <input id="kl-periodo-inicio" aria-label="Início do período" type="date" min={ano.data_inicio} max={ano.data_fim} style={campo} value={novoPeriodo.dataInicio} onChange={(e) => setNovoPeriodo({ ...novoPeriodo, dataInicio: e.target.value })} />
                </div>
                <div>
                  <label style={rotulo} htmlFor="kl-periodo-fim">Término</label>
                  <input id="kl-periodo-fim" aria-label="Término do período" type="date" min={ano.data_inicio} max={ano.data_fim} style={campo} value={novoPeriodo.dataFim} onChange={(e) => setNovoPeriodo({ ...novoPeriodo, dataFim: e.target.value })} />
                </div>
                <button type="submit" disabled={salvando === "periodo"} style={botao(salvando !== "periodo")}>
                  <Plus size={14} /> {salvando === "periodo" ? "Salvando..." : "Adicionar período"}
                </button>
              </form>
            ) : (
              <div style={{ marginTop: 10, fontSize: 12, color: corMuted }}>Todos os períodos do regime já foram cadastrados.</div>
            )}
          </div>
        )}

        <div style={{ borderTop: `1px solid ${corLine}`, paddingTop: 12 }}>
          <div style={{ fontSize: 13, fontWeight: 800, color: corInk, marginBottom: 8 }}>Novo ano letivo</div>
          <div style={{ fontSize: 12, color: corMuted, marginBottom: 8 }}>
            Cada oferta (ensino regular, EJA, técnico...) tem o próprio calendário; anos da mesma oferta não podem se sobrepor.
          </div>
          <form onSubmit={salvarAno} style={{ display: "grid", gridTemplateColumns: "1.2fr 1fr 1fr 1fr 1fr auto", gap: 10, alignItems: "end" }}>
            <div>
              <label style={rotulo} htmlFor="kl-ano-nome">Nome</label>
              <input id="kl-ano-nome" aria-label="Nome do ano letivo" placeholder="Ex.: Ano Letivo 2027" style={campo} value={novoAno.nome} onChange={(e) => setNovoAno({ ...novoAno, nome: e.target.value })} />
            </div>
            <div>
              <label style={rotulo} htmlFor="kl-ano-inicio">Início</label>
              <input id="kl-ano-inicio" aria-label="Início do ano letivo" type="date" style={campo} value={novoAno.dataInicio} onChange={(e) => setNovoAno({ ...novoAno, dataInicio: e.target.value })} />
            </div>
            <div>
              <label style={rotulo} htmlFor="kl-ano-fim">Término</label>
              <input id="kl-ano-fim" aria-label="Término do ano letivo" type="date" style={campo} value={novoAno.dataFim} onChange={(e) => setNovoAno({ ...novoAno, dataFim: e.target.value })} />
            </div>
            <div>
              <label style={rotulo} htmlFor="kl-ano-regime">Divisão</label>
              <select id="kl-ano-regime" aria-label="Divisão do ano letivo" style={campo} value={novoAno.regime} onChange={(e) => setNovoAno({ ...novoAno, regime: e.target.value })}>
                {REGIMES.map((r) => <option key={r.id} value={r.id}>{r.rotulo}</option>)}
              </select>
            </div>
            <div>
              <label style={rotulo} htmlFor="kl-ano-oferta">Oferta</label>
              <select id="kl-ano-oferta" aria-label="Oferta do ano letivo" style={campo} value={novoAno.oferta} onChange={(e) => setNovoAno({ ...novoAno, oferta: e.target.value })}>
                {OFERTAS.map((o) => <option key={o.id} value={o.id}>{o.rotulo}</option>)}
              </select>
            </div>
            <button type="submit" disabled={salvando === "ano"} style={botao(salvando !== "ano")}>
              <Plus size={14} /> {salvando === "ano" ? "Criando..." : "Criar ano letivo"}
            </button>
          </form>
        </div>
      </div>

      {ano && (
        <div style={box}>
          <div style={titulo}><Users size={18} color={corForest} /> Turmas de {ano.nome}</div>
          {turmas === null ? (
            <div style={{ display: "flex", alignItems: "center", gap: 8, color: corMuted, fontSize: 13 }}>
              <Loader2 size={16} className="kl-spin" /> Carregando turmas...
            </div>
          ) : turmas.length === 0 ? (
            <div style={{ color: corMuted, fontSize: 13 }}>Nenhuma turma neste ano letivo.</div>
          ) : (
            <div style={{ display: "flex", flexDirection: "column", gap: 6 }} aria-label="Turmas do ano letivo">
              {turmas.map((t) => (
                <div key={t.id} style={linha}>
                  <div><strong>{t.nome}</strong> · {t.curso?.nome ?? "Curso"} · {t.unidade?.nome ?? "Unidade"}</div>
                  <span style={{ color: corMuted }}>
                    {t.max_alunos ? `${t.max_alunos} vagas · ` : ""}{t.ativa ? "Ativa" : "Inativa"}
                  </span>
                </div>
              ))}
            </div>
          )}

          {encerrado ? (
            <div style={{ marginTop: 10, fontSize: 12, color: corMuted }}>Ano encerrado: não é possível criar novas turmas.</div>
          ) : (
            <form onSubmit={salvarTurma} style={{ display: "grid", gridTemplateColumns: "1.2fr 1fr 1fr 0.6fr auto", gap: 10, alignItems: "end", marginTop: 12 }}>
              <div>
                <label style={rotulo} htmlFor="kl-turma-nome">Nome da turma</label>
                <input id="kl-turma-nome" aria-label="Nome da turma" placeholder="Ex.: 6º Ano A" style={campo} value={novaTurma.nome} onChange={(e) => setNovaTurma({ ...novaTurma, nome: e.target.value })} />
              </div>
              <div>
                <label style={rotulo} htmlFor="kl-turma-curso">Curso</label>
                <select id="kl-turma-curso" aria-label="Curso da turma" style={campo} value={novaTurma.cursoId} onChange={(e) => setNovaTurma({ ...novaTurma, cursoId: e.target.value })}>
                  <option value="">{cursos.length ? "Selecione..." : "Nenhum curso ativo"}</option>
                  {cursos.map((c) => <option key={c.id} value={c.id}>{c.nome}</option>)}
                </select>
              </div>
              <div>
                <label style={rotulo} htmlFor="kl-turma-unidade">Unidade</label>
                <select id="kl-turma-unidade" aria-label="Unidade da turma" style={campo} value={novaTurma.unidadeId} onChange={(e) => setNovaTurma({ ...novaTurma, unidadeId: e.target.value })}>
                  <option value="">{unidades.length ? "Selecione..." : "Nenhuma unidade ativa"}</option>
                  {unidades.map((u) => <option key={u.id} value={u.id}>{u.nome}</option>)}
                </select>
              </div>
              <div>
                <label style={rotulo} htmlFor="kl-turma-vagas">Vagas</label>
                <input id="kl-turma-vagas" aria-label="Vagas da turma" type="number" min="1" max="1000" placeholder="Opcional" style={campo} value={novaTurma.maxAlunos} onChange={(e) => setNovaTurma({ ...novaTurma, maxAlunos: e.target.value })} />
              </div>
              <button type="submit" disabled={salvando === "turma"} style={botao(salvando !== "turma")}>
                <Plus size={14} /> {salvando === "turma" ? "Criando..." : "Criar turma"}
              </button>
            </form>
          )}
          <div style={{ marginTop: 10, fontSize: 12, color: corMuted }}>
            A turma é criada sem professores. Para dar acesso a um professor, use Configurações → Atribuição professor ↔ turma ↔ disciplina.
          </div>
        </div>
      )}
    </div>
  );
}
