// SC-011 (PILOT-READINESS-01): criação de questão pelo professor.
//
// Duas condições do banco (migrations 046/048, inalteradas) definem este fluxo:
// 1. INSERT exige criado_por = current_usuario_id() para o professor
//    (policy questoes_teacher_insert_r4). Sem criado_por, o insert é negado (42501).
// 2. A policy de SELECT do professor usa teacher_question_scope(id, ...), que relê a
//    questão por id. No mesmo comando (INSERT ... RETURNING / return=representation)
//    a linha nova ainda não está no snapshot, então o RETURNING é negado (42501)
//    mesmo com criado_por correto.
// Por isso o cliente gera o id, insere sem RETURNING e relê a questão num comando
// seguinte. Nenhuma regra de RLS é relaxada: a releitura passa pela mesma policy.
// Funções puras quanto ao cliente: recebem o supabase como parâmetro (testável em Node).

export const CAMPOS_QUESTAO = "id, tenant_id, disciplina_id, enunciado, tipo, dificuldade, alternativas, resposta_correta, pontos, ativa, criado_por";
const CAMPOS_QUESTAO_COM_RESPOSTA = `${CAMPOS_QUESTAO}, resposta_esperada`;

const ehColunaLegada = (error) => Boolean(error) && /resposta_esperada|column/i.test(error.message || "");

export function montarPayloadQuestao({ id, tenantId, disciplinaId, criadoPor, enunciado, tipo, dificuldade, alternativas, respostaCorreta, respostaEsperada, pontos }) {
  if (!id) throw new Error("Questão sem id.");
  if (!criadoPor) throw new Error("Questão sem autor (criado_por).");
  return {
    id,
    tenant_id: tenantId,
    disciplina_id: disciplinaId,
    criado_por: criadoPor,
    enunciado,
    tipo,
    dificuldade,
    alternativas: alternativas ?? [],
    resposta_correta: respostaCorreta || null,
    resposta_esperada: respostaEsperada || null,
    pontos: Number(pontos) || 1,
  };
}

export async function inserirQuestao(client, dados, { novoId = () => globalThis.crypto.randomUUID() } = {}) {
  const payload = montarPayloadQuestao({ ...dados, id: novoId() });

  // Sem .select(): return=minimal, sem RETURNING (ver condição 2 acima).
  let { error } = await client.from("questoes").insert(payload);
  let legado = false;
  if (ehColunaLegada(error)) {
    const { resposta_esperada: _respostaEsperada, ...payloadLegado } = payload;
    ({ error } = await client.from("questoes").insert(payloadLegado));
    legado = true;
  }
  if (error) throw error;

  const releitura = (campos) => client.from("questoes").select(campos).eq("id", payload.id).single();
  let { data, error: erroLeitura } = await releitura(legado ? CAMPOS_QUESTAO : CAMPOS_QUESTAO_COM_RESPOSTA);
  if (!legado && ehColunaLegada(erroLeitura)) {
    ({ data, error: erroLeitura } = await releitura(CAMPOS_QUESTAO));
    legado = true;
  }
  if (erroLeitura) throw erroLeitura;
  return legado ? { ...data, resposta_esperada: null } : data;
}
