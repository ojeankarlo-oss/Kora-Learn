import React, { useCallback, useEffect, useMemo, useState } from "react";
import { LogOut, RefreshCw, AlertTriangle, Inbox, GraduationCap } from "lucide-react";
import {
  meusAlunosVinculados, frequenciaDosVinculados, matriculasDosVinculados,
  tentativasDosVinculados, nomesDeTurmasEDisciplinas, resumoPorAluno,
} from "./lib/apiResponsaveis";
import { rotuloParentesco, erroSeguro } from "./lib/vinculos";
import { useTema } from "./TemaContexto";
import { BoletimDoAluno } from "./NotasBoletim";

// Portal do responsável (SC-008, PKG-1). Só mostra o que o banco devolve: as
// policies da migration 054 liberam exclusivamente alunos com vínculo ativo na
// mesma escola. Revogação pelo gestor tira o acesso na hora (próximo carregamento).
const SITUACAO_MATRICULA = { ativa: "Matriculado", trancada: "Trancado", concluida: "Concluído", cancelada: "Cancelado" };

export default function ResponsavelApp({ perfil, onLogout, toast }) {
  const T = useTema();
  const corLine = T.line || "#DDE5E1";
  const corMuted = T.muted || "#5C6E67";
  const corInk = T.ink || "#10201A";
  const corForest = T.forest || "#17604A";
  const corDanger = T.danger || "#C24A3F";

  const [estado, setEstado] = useState({ carregando: true, erro: "", alunos: [] });

  const carregar = useCallback(async () => {
    setEstado((e) => ({ ...e, carregando: true, erro: "" }));
    try {
      const [alunos, freq, matr, tent, nomes] = await Promise.all([
        meusAlunosVinculados(),
        frequenciaDosVinculados(),
        matriculasDosVinculados(),
        tentativasDosVinculados(),
        nomesDeTurmasEDisciplinas(),
      ]);
      const resumo = resumoPorAluno(alunos, freq, tent, nomes);
      const matriculas = Object.fromEntries((matr ?? []).map((m) => [m.usuario_id, m]));
      setEstado({
        carregando: false,
        erro: "",
        alunos: resumo.map((a) => ({ ...a, matricula: matriculas[a.id] ?? null })),
      });
    } catch (e) {
      console.error(erroSeguro(e));
      toast?.("Não foi possível carregar os dados do portal.");
      setEstado((s) => ({ ...s, carregando: false, erro: "Não foi possível carregar os dados dos alunos." }));
    }
  }, [toast]);

  useEffect(() => { carregar(); }, [carregar]);

  const primeiroNome = useMemo(() => (perfil?.nome ?? "").split(" ")[0], [perfil?.nome]);

  return (
    <div style={{ minHeight: "100vh", background: "#F6F8F7" }}>
      <header style={{ display: "flex", justifyContent: "space-between", alignItems: "center", padding: "14px 16px", borderBottom: "1px solid " + corLine, background: "#fff" }}>
        <div className="kl-display" style={{ fontWeight: 800, color: corForest }}>Kora Learn · Responsáveis</div>
        <button onClick={onLogout} style={{ display: "flex", gap: 6, alignItems: "center", background: "none", border: "none", color: corMuted, fontWeight: 600, cursor: "pointer" }}>
          <LogOut size={15} /> Sair
        </button>
      </header>

      <main style={{ padding: "16px 16px 110px", maxWidth: 640, margin: "0 auto" }}>
        <h1 className="kl-display" style={{ fontSize: 22, fontWeight: 800, color: corInk, margin: "4px 0 0" }}>
          Olá, {primeiroNome}!
        </h1>
        <div style={{ fontSize: 13, color: corMuted }}>Acompanhe a frequência e as notas dos alunos vinculados a você.</div>

        {estado.carregando && (
          <div style={{ display: "flex", alignItems: "center", gap: 8, color: corMuted, fontSize: 13, marginTop: 20 }}>
            <RefreshCw className="kl-spin" size={16} /> Carregando...
          </div>
        )}

        {!estado.carregando && estado.erro && (
          <div style={{ marginTop: 16, background: "#fff", border: "1px solid " + corLine, borderRadius: 14, padding: 16, textAlign: "center" }}>
            <AlertTriangle size={26} color={corDanger} />
            <div style={{ color: corDanger, fontSize: 14, fontWeight: 600, marginTop: 6 }}>{estado.erro}</div>
            <button onClick={carregar} style={{ marginTop: 10, padding: "8px 16px", borderRadius: 10, border: "none", background: corForest, color: "#fff", fontWeight: 600, fontSize: 13 }}>
              <RefreshCw size={13} style={{ verticalAlign: -2, marginRight: 6 }} />Tentar de novo
            </button>
          </div>
        )}

        {!estado.carregando && !estado.erro && estado.alunos.length === 0 && (
          <div style={{ marginTop: 16, background: "#fff", border: "1px solid " + corLine, borderRadius: 14, padding: 24, textAlign: "center" }}>
            <Inbox size={28} color={corMuted} />
            <div className="kl-display" style={{ fontWeight: 700, color: corInk, marginTop: 8 }}>Nenhum aluno vinculado</div>
            <div style={{ fontSize: 13, color: corMuted, marginTop: 4 }}>
              Fale com a secretaria da escola para vincular seus alunos a este acesso.
            </div>
          </div>
        )}

        {estado.alunos.map((a) => (
          <section key={a.id} style={{ marginTop: 16, background: "#fff", border: "1px solid " + corLine, borderRadius: 14, padding: 16 }}>
            <div style={{ display: "flex", gap: 8, alignItems: "center" }}>
              <GraduationCap size={18} color={corForest} />
              <div>
                <div className="kl-display" style={{ fontWeight: 800, color: corInk, fontSize: 16 }}>{a.nome}</div>
                <div style={{ fontSize: 12, color: corMuted }}>
                  {rotuloParentesco(a.parentesco)}
                  {a.autorizadoRetirar ? " · autorizado a retirar" : ""}
                  {a.matricula ? ` · ${a.matricula.turmas?.nome ?? "Turma"} · ${SITUACAO_MATRICULA[a.matricula.situacao] ?? a.matricula.situacao}` : " · sem matrícula ativa"}
                </div>
              </div>
            </div>

            <div style={{ display: "flex", gap: 10, marginTop: 12 }}>
              <div style={{ flex: 1, border: "1px solid " + corLine, borderRadius: 10, padding: 10 }}>
                <div style={{ fontSize: 11, color: corMuted, fontWeight: 700, textTransform: "uppercase" }}>Frequência</div>
                <div className="kl-display" style={{ fontSize: 22, fontWeight: 800, color: a.frequenciaGeral != null && a.frequenciaGeral < 75 ? corDanger : corForest }}>
                  {a.frequenciaGeral == null ? "—" : `${a.frequenciaGeral.toLocaleString("pt-BR", { minimumFractionDigits: 1, maximumFractionDigits: 1 })}%`}
                </div>
              </div>
              <div style={{ flex: 1, border: "1px solid " + corLine, borderRadius: 10, padding: 10 }}>
                <div style={{ fontSize: 11, color: corMuted, fontWeight: 700, textTransform: "uppercase" }}>Avaliações</div>
                <div className="kl-display" style={{ fontSize: 22, fontWeight: 800, color: corInk }}>{a.notas.length}</div>
              </div>
            </div>

            {a.frequencia.length > 0 && (
              <div style={{ marginTop: 12 }}>
                <div style={{ fontSize: 12, fontWeight: 700, color: corInk }}>Por disciplina</div>
                {a.frequencia.map((f, i) => (
                  <div key={i} style={{ display: "flex", justifyContent: "space-between", fontSize: 13, color: corInk, marginTop: 4 }}>
                    <span>{f.disciplina} · {f.turma}</span>
                    <span style={{ color: corMuted }}>{f.percentual == null ? "—" : `${Number(f.percentual).toLocaleString("pt-BR")}%`} ({f.totalAulas} aulas)</span>
                  </div>
                ))}
              </div>
            )}

            {a.notas.length > 0 && (
              <div style={{ marginTop: 12 }}>
                <div style={{ fontSize: 12, fontWeight: 700, color: corInk }}>Notas</div>
                {a.notas.map((n) => (
                  <div key={n.id ?? `${n.avaliacao_id}-${n.numero_tentativa}`} style={{ display: "flex", justifyContent: "space-between", fontSize: 13, color: corInk, marginTop: 4 }}>
                    <span>Avaliação · tentativa {n.numero_tentativa}</span>
                    <span style={{ color: n.aprovada === false ? corDanger : corInk }}>
                      {n.nota.toLocaleString("pt-BR")}{n.nota_maxima != null ? ` / ${n.nota_maxima.toLocaleString("pt-BR")}` : ""}
                      {n.percentual != null ? ` (${Number(n.percentual).toLocaleString("pt-BR")}%)` : ""}
                    </span>
                  </div>
                ))}
              </div>
            )}

            <details style={{ marginTop: 12 }} data-testid={`responsavel-boletim-${a.nome}`}>
              <summary style={{ fontSize: 13, fontWeight: 700, color: corForest, cursor: "pointer" }}>Boletim escolar</summary>
              <div style={{ marginTop: 8 }}><BoletimDoAluno alunoId={a.id} T={T} /></div>
            </details>

            {a.frequencia.length === 0 && a.notas.length === 0 && (
              <div style={{ fontSize: 12, color: corMuted, marginTop: 10 }}>Ainda não há chamadas registradas para este aluno.</div>
            )}
          </section>
        ))}
      </main>
    </div>
  );
}
