import React, { useCallback, useEffect, useState } from "react";
import { Link2, Ban, RefreshCw, Loader2 } from "lucide-react";
import {
  listarAtribuicoesProfessor, listarProfessores, listarTurmasAtivas, listarDisciplinasDoCurso,
  criarAtribuicaoProfessor, revogarAtribuicaoProfessor,
} from "./lib/api";
import { mensagemErroAtribuicao } from "./lib/atribuicoes";

// Atribuições canônicas professor–turma–disciplina (SC-004). O cadastro do
// professor continua pelo RH (ficha do colaborador -> "Dar acesso de professor" /
// "Vincular às turmas"), que chega aqui com professorPreSelecionado preenchido.
// Criar e revogar passam pelas RPCs create/revoke_teacher_assignment, que validam
// gestão, escola, curso e estado ativo no banco; a tela só orienta.
export default function VinculosProfessorTurma({ T, toast, professorPreSelecionado }) {
  const [atribuicoes, setAtribuicoes] = useState(null);
  const [erro, setErro] = useState("");
  const [professores, setProfessores] = useState([]);
  const [turmas, setTurmas] = useState([]);
  const [disciplinas, setDisciplinas] = useState([]);
  const [professorId, setProfessorId] = useState("");
  const [turmaId, setTurmaId] = useState("");
  const [disciplinaId, setDisciplinaId] = useState("");
  const [atribuindo, setAtribuindo] = useState(false);
  const [revogandoId, setRevogandoId] = useState(null);

  const corLine = T?.line || "#DDE5E1";
  const corMuted = T?.muted || "#5C6E67";
  const corInk = T?.ink || "#10201A";
  const corForest = T?.forest || "#17604A";
  const corDanger = T?.danger || "#C24A3F";

  const carregar = useCallback(async () => {
    try {
      setErro("");
      const data = await listarAtribuicoesProfessor();
      setAtribuicoes(data);
    } catch (e) {
      console.error(e);
      setErro("Não foi possível carregar as atribuições.");
      setAtribuicoes([]);
    }
  }, []);

  const carregarListas = useCallback(async () => {
    try {
      const [profs, tms] = await Promise.all([listarProfessores(), listarTurmasAtivas()]);
      setProfessores(profs);
      setTurmas(tms);
    } catch (e) {
      console.error(e);
      setProfessores([]);
      setTurmas([]);
    }
  }, []);

  useEffect(() => { carregar(); }, [carregar]);
  useEffect(() => { carregarListas(); }, [carregarListas]);

  // Pre-seleciona o professor vindo do RH (botão "Vincular às turmas").
  useEffect(() => {
    if (professorPreSelecionado?.usuario_id) {
      setProfessorId(professorPreSelecionado.usuario_id);
    }
  }, [professorPreSelecionado]);

  // A disciplina precisa ser do curso da turma escolhida.
  useEffect(() => {
    setDisciplinaId("");
    const turma = turmas.find((t) => String(t.id) === String(turmaId));
    if (!turma?.curso_id) { setDisciplinas([]); return; }
    let ativo = true;
    listarDisciplinasDoCurso(turma.curso_id)
      .then((lista) => { if (ativo) setDisciplinas(lista); })
      .catch((e) => { console.error(e); if (ativo) setDisciplinas([]); });
    return () => { ativo = false; };
  }, [turmaId, turmas]);

  const atribuir = async () => {
    if (!professorId || !turmaId || !disciplinaId) { toast?.("Selecione o professor, a turma e a disciplina."); return; }
    setAtribuindo(true);
    try {
      await criarAtribuicaoProfessor({ professorId, turmaId, disciplinaId });
      toast?.("Atribuição criada ✓");
      setProfessorId(""); setTurmaId(""); setDisciplinaId("");
      await carregar();
    } catch (e) {
      console.error(e);
      toast?.(mensagemErroAtribuicao(e));
    } finally {
      setAtribuindo(false);
    }
  };

  const revogar = async (a) => {
    const descricao = `${a.professor?.nome ?? "professor"} — ${a.turma?.nome ?? "turma"} / ${a.disciplina?.nome ?? "disciplina"}`;
    if (!window.confirm(`Revogar a atribuição de ${descricao}? O histórico é mantido e o professor perde o acesso a esta turma e disciplina.`)) return;
    setRevogandoId(a.id);
    try {
      await revogarAtribuicaoProfessor(a.id);
      toast?.("Atribuição revogada");
      await carregar();
    } catch (e) {
      console.error(e);
      toast?.(mensagemErroAtribuicao(e));
      await carregar();
    } finally {
      setRevogandoId(null);
    }
  };

  const box = { background: T?.card || "#fff", borderRadius: 14, border: `1px solid ${corLine}`, padding: 16, marginTop: 16 };
  const rotulo = { display: "block", fontSize: 12, fontWeight: 700, color: corMuted, marginBottom: 4 };
  const campo = { width: "100%", padding: "8px 10px", borderRadius: 8, border: `1px solid ${corLine}`, fontSize: 13, boxSizing: "border-box" };
  const podeAtribuir = professorId && turmaId && disciplinaId && !atribuindo;

  return (
    <div style={box}>
      <div style={{ fontSize: 15, fontWeight: 800, color: corInk, display: "flex", alignItems: "center", gap: 8, marginBottom: 12 }}>
        <Link2 size={18} color={corForest} /> Atribuição professor ↔ turma ↔ disciplina
      </div>

      {professores.length === 0 && (
        <div style={{ marginBottom: 12, padding: 10, borderRadius: 10, background: "#FFF5E3", color: T?.amber || "#E9A13B", fontSize: 13 }}>
          Nenhum professor ativo cadastrado ainda. Vá até a aba <strong>RH</strong>, abra a ficha do colaborador e use o botão "Dar acesso de professor".
        </div>
      )}

      {professorPreSelecionado?.usuario_id && (
        <div style={{ marginBottom: 12, padding: 10, borderRadius: 10, background: "#EAF6F0", color: corForest, fontSize: 13, fontWeight: 600 }}>
          Professor pré-selecionado: {professorPreSelecionado.nome}. Escolha a turma e a disciplina abaixo e clique em Atribuir.
        </div>
      )}

      <div style={{ display: "grid", gridTemplateColumns: "1fr 1fr 1fr auto", gap: 10, alignItems: "end" }}>
        <div>
          <label style={rotulo}>Professor</label>
          <select style={campo} value={professorId} onChange={(e) => setProfessorId(e.target.value)} disabled={professores.length === 0}>
            <option value="">Selecione...</option>
            {professores.map((p) => (
              <option key={p.id} value={p.id}>{p.nome}</option>
            ))}
          </select>
        </div>
        <div>
          <label style={rotulo}>Turma</label>
          <select style={campo} value={turmaId} onChange={(e) => setTurmaId(e.target.value)} disabled={turmas.length === 0}>
            <option value="">Selecione...</option>
            {turmas.map((t) => (
              <option key={t.id} value={t.id}>{t.nome}</option>
            ))}
          </select>
        </div>
        <div>
          <label style={rotulo}>Disciplina</label>
          <select style={campo} value={disciplinaId} onChange={(e) => setDisciplinaId(e.target.value)} disabled={!turmaId || disciplinas.length === 0}>
            <option value="">{turmaId && disciplinas.length === 0 ? "Curso sem disciplinas" : "Selecione..."}</option>
            {disciplinas.map((d) => (
              <option key={d.id} value={d.id}>{d.nome}</option>
            ))}
          </select>
        </div>
        <button onClick={atribuir} disabled={!podeAtribuir}
          style={{ background: corForest, color: "#fff", border: "none", borderRadius: 10, padding: "8px 16px", fontSize: 13, fontWeight: 700, cursor: podeAtribuir ? "pointer" : "not-allowed", opacity: podeAtribuir ? 1 : 0.6 }}>
          {atribuindo ? "Atribuindo..." : "Atribuir"}
        </button>
      </div>

      <div style={{ marginTop: 16 }}>
        {erro ? (
          <div>
            <div style={{ color: corDanger, fontSize: 13, marginBottom: 8 }}>{erro}</div>
            <button onClick={carregar} style={{ display: "inline-flex", alignItems: "center", gap: 6, border: `1px solid ${corLine}`, background: "none", borderRadius: 999, padding: "6px 14px", fontSize: 13, fontWeight: 700, cursor: "pointer", color: corInk }}>
              <RefreshCw size={14} /> Tentar de novo
            </button>
          </div>
        ) : atribuicoes === null ? (
          <div style={{ display: "flex", alignItems: "center", gap: 8, color: corMuted, fontSize: 13 }}>
            <Loader2 size={16} className="kl-spin" /> Carregando atribuições...
          </div>
        ) : atribuicoes.length === 0 ? (
          <div style={{ color: corMuted, fontSize: 13 }}>Nenhuma atribuição ativa.</div>
        ) : (
          <div style={{ display: "flex", flexDirection: "column", gap: 8 }}>
            {atribuicoes.map((a) => (
              <div key={a.id} style={{ display: "flex", justifyContent: "space-between", alignItems: "center", gap: 8, padding: "8px 12px", border: `1px solid ${corLine}`, borderRadius: 10, flexWrap: "wrap" }}>
                <div style={{ fontSize: 13, color: corInk }}>
                  <strong>{a.professor?.nome ?? "Professor"}</strong> → {a.turma?.nome ?? "Turma"} / {a.disciplina?.nome ?? "Disciplina"}
                </div>
                <button onClick={() => revogar(a)} disabled={revogandoId === a.id}
                  style={{ display: "flex", alignItems: "center", gap: 4, background: "none", border: `1px solid ${corDanger}`, color: corDanger, borderRadius: 10, padding: "5px 10px", fontSize: 12, fontWeight: 700, cursor: revogandoId === a.id ? "not-allowed" : "pointer" }}>
                  <Ban size={13} /> {revogandoId === a.id ? "Revogando..." : "Revogar"}
                </button>
              </div>
            ))}
          </div>
        )}
      </div>
    </div>
  );
}
