import React, { useCallback, useEffect, useMemo, useState } from "react";
import { AlertTriangle, CheckCircle2, Loader2, Lock, RefreshCw, Save, Upload } from "lucide-react";
import {
  boletimMatricula, configurarRegrasAvaliacao, corrigirNotaFechada, correcoesDaNota,
  fecharPeriodoLetivo, importarNotaAvaliacao, lancarNota, matriculasOficiaisDoAluno,
  notasDaMatricula, notasDoDiario, periodosDaTurma, regrasDoAno, tentativasCorrigidas,
  avaliacoesDaTurmaDisciplina,
} from "./lib/apiNotas";
import { alunosDaAtribuicao, listarAnosLetivos, listarTurmasDoAnoLetivo } from "./lib/api";
import { matriculasAtivasDoAno } from "./lib/apiMatriculas";
import {
  formatarFrequencia, formatarNota, lerNota, mediaPrevia, mensagemErroNotas,
  rotuloResultado, rotuloSituacaoDisciplina,
} from "./lib/boletim";

// SC-012 (PKG-3): diário de notas do professor, boletim (aluno, responsável, gestão)
// e painel da gestão (regras, fechamento de períodos, correção justificada). Toda
// autorização e todo cálculo oficial estão no banco (migration 056).

function cores(T) {
  return {
    line: T?.line || "#DDE5E1", muted: T?.muted || "#5C6E67", ink: T?.ink || "#10201A",
    forest: T?.forest || "#17604A", danger: T?.danger || "#C24A3F", card: T?.card || "#fff",
  };
}
const inp = (c) => ({ padding: "7px 9px", borderRadius: 8, border: `1px solid ${c.line}`, fontSize: 13 });
const btn = (c, ghost) => ({
  display: "inline-flex", alignItems: "center", gap: 6, background: ghost ? "none" : c.forest, color: ghost ? c.forest : "#fff",
  border: ghost ? `1px solid ${c.line}` : "none", borderRadius: 999, padding: "6px 14px", fontSize: 12, fontWeight: 700, cursor: "pointer",
});

/* ---------------------------- Boletim (leitura) ---------------------------- */
export function BoletimView({ boletim, T }) {
  const c = cores(T);
  if (!boletim) return null;
  const per = boletim.periodos ?? [];
  const th = { textAlign: "left", fontSize: 11, color: c.muted, fontWeight: 700, padding: "6px 4px", borderBottom: `1px solid ${c.line}` };
  const td = { fontSize: 13, color: c.ink, padding: "6px 4px", borderBottom: `1px solid ${c.line}` };
  return (
    <div data-testid="boletim">
      <div style={{ fontWeight: 800, color: c.ink }}>{boletim.aluno} · {boletim.turma}</div>
      <div style={{ fontSize: 12, color: c.muted, marginBottom: 8 }}>
        {boletim.ano_letivo?.nome} · média mínima {formatarNota(boletim.ano_letivo?.nota_minima_aprovacao)}
        {boletim.ano_letivo?.exige_frequencia ? ` · frequência mínima ${formatarFrequencia(boletim.ano_letivo?.frequencia_minima)}` : ""}
        {` · ${boletim.periodos_fechados}/${boletim.periodos_total} períodos fechados`}
      </div>
      <div style={{ overflowX: "auto" }}>
        <table style={{ width: "100%", borderCollapse: "collapse" }}>
          <thead>
            <tr>
              <th style={th}>Disciplina</th>
              {per.map((p) => <th key={p.id} style={th}>{p.nome}{p.fechado ? " 🔒" : ""}</th>)}
              <th style={th}>Média final</th><th style={th}>Frequência</th><th style={th}>Situação</th>
            </tr>
          </thead>
          <tbody>
            {(boletim.disciplinas ?? []).map((d) => (
              <tr key={d.disciplina_id} data-testid={`boletim-linha-${d.disciplina}`}>
                <td style={{ ...td, fontWeight: 700 }}>{d.disciplina}</td>
                {(d.periodos ?? []).map((p) => (
                  <td key={p.periodo_id} style={td} data-testid="boletim-media-periodo">
                    {formatarNota(p.media)}
                    <div style={{ fontSize: 11, color: c.muted }}>{formatarFrequencia(p.frequencia)} · {p.faltas ?? 0} falta(s)</div>
                  </td>
                ))}
                <td style={{ ...td, fontWeight: 700 }} data-testid="boletim-media-final">{formatarNota(d.media_final)}</td>
                <td style={td}>{formatarFrequencia(d.frequencia_final)}</td>
                <td style={td} data-testid="boletim-situacao">{rotuloSituacaoDisciplina(d.situacao)}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      <div style={{ marginTop: 8, fontSize: 13, fontWeight: 700, color: c.ink }} data-testid="boletim-resultado">
        Resultado: {rotuloResultado(boletim.resultado)}
      </div>
      <div style={{ fontSize: 11, color: c.muted, marginTop: 4 }}>
        "—" indica avaliação ainda não lançada (nunca é considerada zero). Recuperação e decisões de conselho não são automáticas.
      </div>
    </div>
  );
}

export function BoletimDaMatricula({ matriculaId, T }) {
  const c = cores(T);
  const [estado, setEstado] = useState({ carregando: true, erro: "", boletim: null });
  const carregar = useCallback(async () => {
    setEstado({ carregando: true, erro: "", boletim: null });
    try { setEstado({ carregando: false, erro: "", boletim: await boletimMatricula(matriculaId) }); }
    catch (e) { setEstado({ carregando: false, erro: mensagemErroNotas(e), boletim: null }); }
  }, [matriculaId]);
  useEffect(() => { carregar(); }, [carregar]);
  if (estado.carregando) return <div style={{ fontSize: 13, color: c.muted }}><Loader2 size={14} className="kl-spin" /> Carregando boletim...</div>;
  if (estado.erro) return <div style={{ fontSize: 13, color: c.danger }} data-testid="boletim-erro">{estado.erro}</div>;
  return <BoletimView boletim={estado.boletim} T={T} />;
}

// Aluno (o próprio) ou responsável (aluno vinculado): matrículas oficiais visíveis pela RLS.
export function BoletimDoAluno({ alunoId, T }) {
  const c = cores(T);
  const [matriculas, setMatriculas] = useState(null);
  const [sel, setSel] = useState(null);
  const [erro, setErro] = useState("");
  useEffect(() => {
    let vivo = true;
    matriculasOficiaisDoAluno(alunoId)
      .then((m) => { if (vivo) { setMatriculas(m); setSel(m[0]?.id ?? null); } })
      .catch((e) => { if (vivo) { setErro(mensagemErroNotas(e)); setMatriculas([]); } });
    return () => { vivo = false; };
  }, [alunoId]);
  if (erro) return <div style={{ fontSize: 13, color: c.danger }}>{erro}</div>;
  if (matriculas === null) return <div style={{ fontSize: 13, color: c.muted }}>Carregando boletim...</div>;
  if (!matriculas.length) return <div style={{ fontSize: 13, color: c.muted }} data-testid="boletim-vazio">Nenhuma matrícula com boletim disponível.</div>;
  return (
    <div>
      {matriculas.length > 1 && (
        <select value={sel ?? ""} onChange={(e) => setSel(e.target.value)} style={{ ...inp(c), marginBottom: 8 }}>
          {matriculas.map((m) => <option key={m.id} value={m.id}>Matrícula de {m.data_matricula}</option>)}
        </select>
      )}
      {sel && <BoletimDaMatricula key={sel} matriculaId={sel} T={T} />}
    </div>
  );
}

/* ------------------------- Diário de notas (professor) ------------------------- */
export function DiarioNotas({ turma, T, toast }) {
  const c = cores(T);
  const [periodos, setPeriodos] = useState(null);
  const [periodoId, setPeriodoId] = useState("");
  const [alunos, setAlunos] = useState([]);
  const [notas, setNotas] = useState([]);
  const [instrumento, setInstrumento] = useState("");
  const [valores, setValores] = useState({});
  const [erro, setErro] = useState("");
  const [salvando, setSalvando] = useState(false);
  const [avaliacoes, setAvaliacoes] = useState([]);
  const [importacao, setImportacao] = useState({ avaliacaoId: "", instrumento: "" });

  const periodo = (periodos ?? []).find((p) => p.id === periodoId);

  useEffect(() => {
    let vivo = true;
    setErro("");
    Promise.all([
      periodosDaTurma(turma.turmaId),
      alunosDaAtribuicao({ atribuicaoId: turma.opcaoId, turmaId: turma.turmaId, disciplinaId: turma.disciplinaId }),
      avaliacoesDaTurmaDisciplina({ turmaId: turma.turmaId, disciplinaId: turma.disciplinaId }),
    ]).then(([p, a, av]) => {
      if (!vivo) return;
      setPeriodos(p); setAlunos(a); setAvaliacoes(av);
      setPeriodoId((atual) => atual || (p.find((x) => !x.fechado) ?? p[0])?.id || "");
    }).catch((e) => { if (vivo) { setErro(mensagemErroNotas(e)); setPeriodos([]); } });
    return () => { vivo = false; };
  }, [turma.turmaId, turma.disciplinaId, turma.opcaoId]);

  const carregarNotas = useCallback(async () => {
    if (!periodoId) return;
    try { setNotas(await notasDoDiario({ turmaId: turma.turmaId, disciplinaId: turma.disciplinaId, periodoId })); }
    catch (e) { setErro(mensagemErroNotas(e)); }
  }, [periodoId, turma.turmaId, turma.disciplinaId]);
  useEffect(() => { carregarNotas(); }, [carregarNotas]);

  const instrumentos = useMemo(() => [...new Set(notas.map((n) => n.instrumento))], [notas]);

  async function salvar() {
    const nome = instrumento.trim();
    if (!nome) { toast?.("Informe o nome da avaliação (ex.: Prova 1)."); return; }
    const itens = Object.entries(valores).filter(([, v]) => String(v).trim() !== "");
    for (const [, v] of itens) if (lerNota(v) === null) { toast?.("A nota deve estar entre 0 e 10, com até duas casas decimais."); return; }
    setSalvando(true);
    let ok = 0;
    try {
      for (const [matriculaId, v] of itens) {
        await lancarNota({ matriculaId, disciplinaId: turma.disciplinaId, periodoId, instrumento: nome, nota: lerNota(v) });
        ok += 1;
      }
      toast?.(`${ok} nota(s) salva(s).`);
      setValores({});
    } catch (e) { toast?.(mensagemErroNotas(e)); }
    finally { setSalvando(false); carregarNotas(); }
  }

  async function importar() {
    try {
      const tentativas = await tentativasCorrigidas(importacao.avaliacaoId);
      const daTurma = new Set(alunos.map((a) => String(a.matriculaId)));
      const ultimas = new Map();
      for (const t of tentativas) if (daTurma.has(String(t.matricula_id)) && !ultimas.has(t.matricula_id)) ultimas.set(t.matricula_id, t);
      let ok = 0; let falhas = 0;
      for (const t of ultimas.values()) {
        try { await importarNotaAvaliacao({ tentativaId: t.id, periodoId, instrumento: importacao.instrumento.trim() }); ok += 1; }
        catch { falhas += 1; }
      }
      toast?.(`Importação: ${ok} nota(s) importada(s)${falhas ? `, ${falhas} recusada(s)` : ""}.`);
    } catch (e) { toast?.(mensagemErroNotas(e)); }
    carregarNotas();
  }

  const box = { background: c.card, borderRadius: 14, border: `1px solid ${c.line}`, padding: 14, marginBottom: 14 };
  if (erro) return <div style={{ ...box, color: c.danger, fontSize: 13 }} data-testid="diario-erro"><AlertTriangle size={14} /> {erro}</div>;
  if (periodos === null) return <div style={{ fontSize: 13, color: c.muted }}><Loader2 size={14} className="kl-spin" /> Carregando diário...</div>;
  if (!periodos.length) return <div style={{ ...box, fontSize: 13, color: c.muted }}>A turma ainda não tem períodos letivos cadastrados.</div>;

  return (
    <div data-testid="diario-notas">
      <div style={box}>
        <label style={{ fontSize: 12, fontWeight: 700, color: c.ink }}>Período&nbsp;
          <select data-testid="diario-periodo" value={periodoId} onChange={(e) => setPeriodoId(e.target.value)} style={inp(c)}>
            {periodos.map((p) => <option key={p.id} value={p.id}>{p.nome}{p.fechado ? " (fechado)" : ""}</option>)}
          </select>
        </label>
        {periodo?.fechado && (
          <div style={{ fontSize: 12, color: c.muted, marginTop: 8 }}><Lock size={12} /> Período fechado: alterações só pela gestão, com justificativa.</div>
        )}
      </div>

      {!periodo?.fechado && (
        <div style={box}>
          <div style={{ fontWeight: 800, color: c.ink, marginBottom: 8 }}>Lançar notas (0 a 10)</div>
          <input data-testid="diario-instrumento" placeholder="Avaliação (ex.: Prova 1)" value={instrumento}
            onChange={(e) => setInstrumento(e.target.value)} style={{ ...inp(c), width: "100%", marginBottom: 8 }} list="diario-instrumentos" />
          <datalist id="diario-instrumentos">{instrumentos.map((i) => <option key={i} value={i} />)}</datalist>
          {alunos.map((a) => (
            <div key={a.id} style={{ display: "flex", justifyContent: "space-between", alignItems: "center", padding: "4px 0" }}>
              <span style={{ fontSize: 13, color: c.ink }}>{a.nome}</span>
              <input data-testid={`diario-nota-${a.nome}`} inputMode="decimal" placeholder="—" value={valores[a.matriculaId] ?? ""}
                onChange={(e) => setValores((v) => ({ ...v, [a.matriculaId]: e.target.value }))} style={{ ...inp(c), width: 70, textAlign: "right" }} />
            </div>
          ))}
          <button data-testid="diario-salvar" disabled={salvando} onClick={salvar} style={{ ...btn(c), marginTop: 10 }}>
            <Save size={13} /> {salvando ? "Salvando..." : "Salvar notas"}
          </button>
          <div style={{ fontSize: 11, color: c.muted, marginTop: 6 }}>Campo em branco não é lançado (nota ausente não vira zero).</div>
        </div>
      )}

      {!periodo?.fechado && avaliacoes.length > 0 && (
        <div style={box}>
          <div style={{ fontWeight: 800, color: c.ink, marginBottom: 8 }}>Importar avaliação online (corrigida)</div>
          <select value={importacao.avaliacaoId} onChange={(e) => setImportacao((s) => ({ ...s, avaliacaoId: e.target.value }))} style={{ ...inp(c), marginRight: 6 }}>
            <option value="">Escolha a avaliação</option>
            {avaliacoes.map((a) => <option key={a.id} value={a.id}>{a.titulo}</option>)}
          </select>
          <input placeholder="Nome no boletim" value={importacao.instrumento} onChange={(e) => setImportacao((s) => ({ ...s, instrumento: e.target.value }))} style={inp(c)} />
          <button disabled={!importacao.avaliacaoId || !importacao.instrumento.trim()} onClick={importar} style={{ ...btn(c, true), marginLeft: 6 }}>
            <Upload size={13} /> Importar
          </button>
          <div style={{ fontSize: 11, color: c.muted, marginTop: 6 }}>Percentual da última tentativa corrigida ÷ 10. A origem fica registrada e a nota importada não pode ser editada.</div>
        </div>
      )}

      <div style={box}>
        <div style={{ fontWeight: 800, color: c.ink, marginBottom: 8 }}>Notas do período</div>
        {alunos.map((a) => {
          const doAluno = notas.filter((n) => String(n.matricula_id) === String(a.matriculaId));
          return (
            <div key={a.id} style={{ fontSize: 13, color: c.ink, padding: "4px 0", borderBottom: `1px solid ${c.line}` }} data-testid={`diario-linha-${a.nome}`}>
              <b>{a.nome}</b> · média {formatarNota(mediaPrevia(doAluno))}
              <div style={{ fontSize: 12, color: c.muted }}>
                {doAluno.length ? doAluno.map((n) => `${n.instrumento}: ${formatarNota(n.nota)}${n.origem === "avaliacao_online" ? " (online)" : ""}`).join(" · ") : "sem notas lançadas"}
              </div>
            </div>
          );
        })}
      </div>
    </div>
  );
}

/* ----------------------------- Gestão ----------------------------- */
export function GestaoNotasBoletins({ T, toast }) {
  const c = cores(T);
  const [anos, setAnos] = useState(null);
  const [anoId, setAnoId] = useState("");
  const [regras, setRegras] = useState(null);
  const [form, setForm] = useState({ notaMinima: "6", frequenciaMinima: "75", exigeFrequencia: true });
  const [turmas, setTurmas] = useState([]);
  const [turmaId, setTurmaId] = useState("");
  const [periodos, setPeriodos] = useState([]);
  const [matriculas, setMatriculas] = useState([]);
  const [matriculaId, setMatriculaId] = useState("");
  const [versao, setVersao] = useState(0);
  const [notasFechadas, setNotasFechadas] = useState([]);
  const [correcoes, setCorrecoes] = useState([]);
  const [corr, setCorr] = useState({ notaId: "", valor: "", justificativa: "" });

  useEffect(() => {
    listarAnosLetivos().then((a) => { setAnos(a); setAnoId(a[0]?.id ?? ""); }).catch((e) => { toast?.(mensagemErroNotas(e)); setAnos([]); });
  }, [toast]);

  useEffect(() => {
    if (!anoId) return;
    let vivo = true;
    Promise.all([regrasDoAno(anoId), listarTurmasDoAnoLetivo(anoId), matriculasAtivasDoAno(anoId)])
      .then(([r, t, m]) => {
        if (!vivo) return;
        setRegras(r); setTurmas(t); setMatriculas(m);
        // Recarga (versao) preserva a seleção que ainda existe no ano.
        setTurmaId((atual) => (t.some((x) => x.id === atual) ? atual : t[0]?.id ?? ""));
        setMatriculaId((atual) => (m.some((x) => x.id === atual) ? atual : ""));
        if (r) setForm({ notaMinima: String(r.nota_minima_aprovacao), frequenciaMinima: String(r.frequencia_minima), exigeFrequencia: r.exige_frequencia });
      }).catch((e) => toast?.(mensagemErroNotas(e)));
    return () => { vivo = false; };
  }, [anoId, toast, versao]);

  useEffect(() => {
    if (!turmaId) { setPeriodos([]); return; }
    periodosDaTurma(turmaId).then(setPeriodos).catch((e) => toast?.(mensagemErroNotas(e)));
  }, [turmaId, toast, versao]);

  useEffect(() => {
    if (!matriculaId) { setNotasFechadas([]); setCorrecoes([]); return; }
    notasDaMatricula(matriculaId).then(async (n) => {
      setNotasFechadas(n);
      setCorrecoes(await correcoesDaNota(n.map((x) => x.id)));
    }).catch((e) => toast?.(mensagemErroNotas(e)));
  }, [matriculaId, toast, versao]);

  async function salvarRegras() {
    try {
      await configurarRegrasAvaliacao({ anoLetivoId: anoId, notaMinima: lerNota(form.notaMinima) ?? form.notaMinima, frequenciaMinima: form.frequenciaMinima.replace(",", "."), exigeFrequencia: form.exigeFrequencia });
      toast?.("Regras de avaliação salvas."); setVersao((v) => v + 1);
    } catch (e) { toast?.(mensagemErroNotas(e)); }
  }
  async function fechar(p) {
    if (!window.confirm(`Fechar "${p.nome}"? Depois de fechado, as notas só mudam por correção justificada da gestão.`)) return;
    try { await fecharPeriodoLetivo(p.id); toast?.("Período fechado."); setVersao((v) => v + 1); }
    catch (e) { toast?.(mensagemErroNotas(e)); }
  }
  async function corrigir() {
    const valor = lerNota(corr.valor);
    if (valor === null) { toast?.("A nota deve estar entre 0 e 10, com até duas casas decimais."); return; }
    try {
      await corrigirNotaFechada({ notaId: corr.notaId, novaNota: valor, justificativa: corr.justificativa.trim() });
      toast?.("Nota corrigida e registrada na trilha de auditoria.");
      setCorr({ notaId: "", valor: "", justificativa: "" }); setVersao((v) => v + 1);
    } catch (e) { toast?.(mensagemErroNotas(e)); }
  }

  const fechados = new Set(periodos.filter((p) => p.fechado).map((p) => p.id));
  const notasCorrigiveis = notasFechadas.filter((n) => fechados.has(n.periodo_letivo_id));
  const box = { background: c.card, borderRadius: 14, border: `1px solid ${c.line}`, padding: 14, marginBottom: 14 };
  const planejamento = regras?.situacao === "planejamento";

  if (anos === null) return <div style={{ fontSize: 13, color: c.muted }}>Carregando...</div>;
  if (!anos.length) return <div style={box}>Cadastre um ano letivo em "Ano letivo e turmas".</div>;

  return (
    <div data-testid="gestao-notas" style={{ padding: "0 4px" }}>
      <div style={box}>
        <label style={{ fontSize: 12, fontWeight: 700, color: c.ink }}>Ano letivo&nbsp;
          <select data-testid="gestao-notas-ano" value={anoId} onChange={(e) => setAnoId(e.target.value)} style={inp(c)}>
            {anos.map((a) => <option key={a.id} value={a.id}>{a.nome} ({a.situacao})</option>)}
          </select>
        </label>
      </div>

      <div style={box}>
        <div style={{ fontWeight: 800, color: c.ink, marginBottom: 6 }}>Regras de avaliação do ano</div>
        <div style={{ display: "flex", gap: 8, flexWrap: "wrap", alignItems: "center" }}>
          <label style={{ fontSize: 12 }}>Média mínima <input disabled={!planejamento} value={form.notaMinima} onChange={(e) => setForm((f) => ({ ...f, notaMinima: e.target.value }))} style={{ ...inp(c), width: 60 }} /></label>
          <label style={{ fontSize: 12 }}>Frequência mínima (%) <input disabled={!planejamento} value={form.frequenciaMinima} onChange={(e) => setForm((f) => ({ ...f, frequenciaMinima: e.target.value }))} style={{ ...inp(c), width: 60 }} /></label>
          <label style={{ fontSize: 12 }}><input type="checkbox" disabled={!planejamento} checked={form.exigeFrequencia} onChange={(e) => setForm((f) => ({ ...f, exigeFrequencia: e.target.checked }))} /> Exigir frequência</label>
          {planejamento && <button onClick={salvarRegras} style={btn(c)}><Save size={13} /> Salvar regras</button>}
        </div>
        <div style={{ fontSize: 11, color: c.muted, marginTop: 6 }}>
          {planejamento ? "Editáveis até o início do ano letivo." : "Congeladas: o ano letivo já foi iniciado."} Média aritmética simples, duas casas decimais.
        </div>
      </div>

      <div style={box}>
        <div style={{ fontWeight: 800, color: c.ink, marginBottom: 6 }}>Fechamento de períodos</div>
        <select data-testid="gestao-notas-turma" value={turmaId} onChange={(e) => setTurmaId(e.target.value)} style={{ ...inp(c), marginBottom: 8 }}>
          {turmas.map((t) => <option key={t.id} value={t.id}>{t.nome}</option>)}
        </select>
        {periodos.map((p) => (
          <div key={p.id} style={{ display: "flex", justifyContent: "space-between", alignItems: "center", padding: "4px 0", fontSize: 13 }}>
            <span>{p.nome} · {p.data_inicio} a {p.data_fim}</span>
            {p.fechado
              ? <span style={{ color: c.muted }} data-testid={`periodo-fechado-${p.nome}`}><Lock size={12} /> Fechado</span>
              : <button data-testid={`fechar-${p.nome}`} onClick={() => fechar(p)} style={btn(c, true)}><CheckCircle2 size={13} /> Fechar período</button>}
          </div>
        ))}
        <div style={{ fontSize: 11, color: c.muted, marginTop: 6 }}>Fechamento em ordem e irreversível; vale para todas as turmas do ano.</div>
      </div>

      <div style={box}>
        <div style={{ fontWeight: 800, color: c.ink, marginBottom: 6 }}>Boletins</div>
        <select data-testid="gestao-notas-matricula" value={matriculaId} onChange={(e) => setMatriculaId(e.target.value)} style={{ ...inp(c), marginBottom: 10 }}>
          <option value="">Escolha o estudante</option>
          {matriculas.map((m) => <option key={m.id} value={m.id}>{m.aluno?.nome ?? "Estudante"}</option>)}
        </select>
        {matriculaId && <BoletimDaMatricula key={`${matriculaId}-${versao}`} matriculaId={matriculaId} T={T} />}
      </div>

      {matriculaId && notasCorrigiveis.length > 0 && (
        <div style={box}>
          <div style={{ fontWeight: 800, color: c.ink, marginBottom: 6 }}>Correção de nota em período fechado</div>
          <select data-testid="correcao-nota" value={corr.notaId} onChange={(e) => setCorr((s) => ({ ...s, notaId: e.target.value }))} style={{ ...inp(c), marginBottom: 6 }}>
            <option value="">Escolha a nota</option>
            {notasCorrigiveis.map((n) => <option key={n.id} value={n.id}>{n.instrumento}: {formatarNota(n.nota)}{n.origem === "avaliacao_online" ? " (online)" : ""}</option>)}
          </select>
          <input data-testid="correcao-valor" placeholder="Nova nota" value={corr.valor} onChange={(e) => setCorr((s) => ({ ...s, valor: e.target.value }))} style={{ ...inp(c), width: 90, marginLeft: 6 }} />
          <textarea data-testid="correcao-justificativa" placeholder="Justificativa (mínimo 15 caracteres)" value={corr.justificativa}
            onChange={(e) => setCorr((s) => ({ ...s, justificativa: e.target.value }))} style={{ ...inp(c), width: "100%", minHeight: 60, marginTop: 6 }} />
          <button data-testid="correcao-salvar" disabled={!corr.notaId} onClick={corrigir} style={{ ...btn(c), marginTop: 6 }}><RefreshCw size={13} /> Corrigir com justificativa</button>
          {correcoes.length > 0 && (
            <div style={{ marginTop: 10 }} data-testid="correcao-trilha">
              <div style={{ fontSize: 12, fontWeight: 700, color: c.ink }}>Trilha de correções</div>
              {correcoes.map((x) => (
                <div key={x.id} style={{ fontSize: 12, color: c.muted }}>
                  {new Date(x.corrigido_em).toLocaleString("pt-BR")}: {formatarNota(x.valor_anterior)} → {formatarNota(x.valor_novo)} · {x.justificativa}
                </div>
              ))}
            </div>
          )}
        </div>
      )}
    </div>
  );
}
