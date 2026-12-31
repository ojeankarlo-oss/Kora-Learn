// ============================================================
// KORA LEARN — Camada de dados v2 (casa com a migration 001)
// Salvar em: src/lib/api.js
// ============================================================
import { supabase } from "./supabaseClient";
import { opcoesDoGestor, opcoesDoProfessor, alunosDaRoster, conferirPresencasSalvas } from "./atribuicoes";
import { inserirQuestao } from "./questoes";
import { convitePendente, limparConvitePendente } from "./vinculos";

/* ---------------- AUTENTICACAO ---------------- */

export async function cadastrarNovaConta(email, senha) {
  const { data, error } = await supabase.auth.signUp({ email, password: senha });
  if (error) throw error;
  return data; // data.session pode vir nulo se o projeto exigir confirmação de e-mail
}

export async function meuStatusOnboarding() {
  const { data, error } = await supabase.rpc("meu_status_onboarding");
  if (error) throw error;
  return data; // { tem_tenant, email }
}

export async function criarMinhaEscola({ nomeEscola, slug, nomeGestor }) {
  const { data, error } = await supabase.rpc("criar_minha_escola", {
    p_nome_escola: nomeEscola,
    p_slug: slug,
    p_nome_gestor: nomeGestor,
  });
  if (error) throw error; // error.message já vem em português (RAISE EXCEPTION da função)
  return data; // { tenant_id, slug, usuario_id }
}

export async function entrarComEmail(email, senha) {
  const { data, error } = await supabase.auth.signInWithPassword({
    email,
    password: senha,
  });
  if (error) throw error;
  const convite = new URLSearchParams(window.location.search).get("convite");
  if (convite && data.user) {
    const { data: existente, error: consultaError } = await supabase.from("usuarios")
      .select("id").eq("auth_user_id", data.user.id).maybeSingle();
    if (consultaError) throw consultaError;
    if (!existente) {
      const { error: vinculoError } = await supabase.rpc("vincular_minha_conta", { p_convite: convite });
      if (vinculoError) throw vinculoError;
    }
  }
  return data.user;
}

export async function sair() {
  await supabase.auth.signOut();
}

// Perfil de aplicacao (tabela usuarios) do usuario logado
export async function meuPerfil() {
  const { data: { user } } = await supabase.auth.getUser();
  if (!user) return null;
  const { data, error } = await supabase
    .from("usuarios")
    .select("id, tenant_id, perfil, nome, email, avatar_url, pref_fonte, pref_alto_contraste")
    .eq("auth_user_id", user.id)
    .single();
  if (error) throw error;
  return data;
}

// Atualiza as preferências de acessibilidade (fonte/contraste) do usuário logado.
// Só envia os campos informados, para não sobrescrever o outro com undefined.
export async function salvarPreferenciasAcessibilidade({ prefFonte, prefAltoContraste } = {}) {
  const perfil = await meuPerfil();
  if (!perfil) return;
  const patch = {};
  if (prefFonte !== undefined) patch.pref_fonte = prefFonte;
  if (prefAltoContraste !== undefined) patch.pref_alto_contraste = prefAltoContraste;
  if (Object.keys(patch).length === 0) return;
  const { error } = await supabase.from("usuarios").update(patch).eq("id", perfil.id);
  if (error) throw error;
}

/* ---------------- CATALOGO + PROGRESSO (ALUNO) ---------------- */

export async function meusCursos(usuarioId) {
  const { data, error } = await supabase
    .from("matriculas")
    .select(`
      id, situacao, unidade_id,
      unidade:unidades!matriculas_unidade_tenant_fk_sc003 ( id, nome ),
      curso:cursos!matriculas_curso_tenant_fk_sc003 (
        id, nome, imagem_url,
        disciplinas!disciplinas_curso_tenant_fk_sc003 (
          id, nome, ordem,
          aulas!aulas_disciplina_tenant_fk_sc003 (
            id, titulo, tipo, url_video, duracao_seg, ordem,
            progresso:progresso_aulas!progresso_aula_tenant_fk_sc003 ( concluida, percentual_assistido )
          )
        )
      )
    `)
    .eq("usuario_id", usuarioId)
    .eq("situacao", "ativa");
  if (error) throw error;
  return data ?? [];
}

export async function concluirAula(usuarioId, tenantId, aulaId) {
  const { error } = await supabase.from("progresso_aulas").upsert(
    {
      usuario_id: usuarioId,
      tenant_id: tenantId,
      aula_id: aulaId,
      percentual_assistido: 100,
      concluida: true,
      data_conclusao: new Date().toISOString(),
    },
    { onConflict: "usuario_id,aula_id" }
  );
  if (error) throw error;
}

/* ---------------- PRE-MATRICULA PUBLICA ---------------- */

export async function criarPreMatricula({
  tenantSlug, cursoId, nome, email, telefone, origem = "site", unidadeId = null,
  temNecessidadeEspecifica = false, necessidadesEspecificas = null,
}) {
  const { error } = await supabase.rpc("criar_lead_publico", {
    p_tenant_slug: tenantSlug,
    p_curso_id: cursoId ?? null,
    p_unidade_id: unidadeId ?? null,
    p_nome: nome,
    p_email: email,
    p_telefone: telefone || null,
    p_origem: origem,
    p_tem_necessidade_especifica: !!temNecessidadeEspecifica,
    p_necessidades_especificas: necessidadesEspecificas && necessidadesEspecificas.length ? necessidadesEspecificas : null,
  });
  if (error) throw error;
}

/* ---------------- PAINEL DO GESTOR ---------------- */

export async function kpisDoTenant() {
  const hoje = new Date().toISOString().slice(0, 10);
  const inicioMes = hoje.slice(0, 8) + "01";

  const [ativos, matriculasHoje, leadsNovos] = await Promise.all([
    supabase.from("matriculas").select("id", { count: "exact", head: true }).eq("situacao", "ativa"),
    supabase.from("matriculas").select("id", { count: "exact", head: true }).gte("data_matricula", hoje),
    supabase.from("leads").select("id", { count: "exact", head: true }).eq("situacao", "novo").gte("created_at", inicioMes),
  ]);

  return {
    alunosAtivos: ativos.count ?? 0,
    matriculasHoje: matriculasHoje.count ?? 0,
    leadsNovosNoMes: leadsNovos.count ?? 0,
  };
}

export async function listarCursos() {
  const { data, error } = await supabase
    .from("cursos")
    .select("id, nome")
    .eq("ativo", true)
    .order("nome");
  if (error) throw error;
  return data ?? [];
}

export async function listarLeads(unidadeId) {
  let query = supabase
    .from("leads")
    .select("id, nome, email, telefone, origem, situacao, created_at, unidade_id, tem_necessidade_especifica, necessidades_especificas, curso:cursos!leads_curso_tenant_fk_sc003(nome), unidade:unidades!leads_unidade_tenant_fk_sc003(id, nome)")
    .order("created_at", { ascending: false })
    .limit(50);
  if (unidadeId) query = query.eq("unidade_id", unidadeId);
  const { data, error } = await query;
  if (error) throw error;
  return data ?? [];
}

export async function listarMatriculas(unidadeId) {
  let query = supabase
    .from("matriculas")
    .select("id, situacao, data_matricula, created_at, unidade_id, aluno:usuarios!matriculas_usuario_tenant_fk_sc003(id, nome, email, telefone, tem_necessidade_especifica, necessidades_especificas), curso:cursos!matriculas_curso_tenant_fk_sc003(id, nome), unidade:unidades!matriculas_unidade_tenant_fk_sc003(id, nome)")
    .order("created_at", { ascending: false })
    .limit(200);
  if (unidadeId) query = query.eq("unidade_id", unidadeId);
  const { data, error } = await query;
  if (error) throw error;
  return data ?? [];
}

export async function atualizarSituacaoMatricula(matriculaId, situacao) {
  const { error } = await supabase
    .from("matriculas")
    .update({ situacao })
    .eq("id", matriculaId);
  if (error) throw error;
}

export async function listarCursosPublico(tenantSlug) {
  const { data, error } = await supabase.rpc("listar_cursos_publicos", {
    p_tenant_slug: tenantSlug,
  });
  if (error) throw error;
  return data ?? [];
}

/* ---------------- CURSOS / DISCIPLINAS / AULAS (GESTOR — AUTOSSERVIÇO) ----------------
   Cadastro dos cursos e da grade (disciplinas/aulas) direto pelo gestor, sem
   depender de ninguém rodando SQL. RLS de cursos/disciplinas/aulas já restringe
   staff ao próprio tenant (migration 001) — as consultas abaixo não filtram
   tenant_id manualmente, na mesma convenção de listarColaboradores/listarUnidades. */

export async function listarCursosDoGestor() {
  const { data, error } = await supabase
    .from("cursos")
    .select("*")
    .order("ordem")
    .order("nome");
  if (error) throw error;
  return data ?? [];
}

export async function criarCurso({ nome, descricao, nivel, area, cargaHoraria, precoCentavos, imagemUrl }) {
  const perfil = await meuPerfil();
  const { data, error } = await supabase
    .from("cursos")
    .insert({
      tenant_id: perfil.tenant_id,
      nome,
      descricao: descricao || null,
      nivel,
      area: area || null,
      carga_horaria: cargaHoraria ?? null,
      preco_centavos: precoCentavos ?? null,
      imagem_url: imagemUrl || null,
      ativo: true,
    })
    .select()
    .single();
  if (error) throw error;
  return data;
}

export async function atualizarCurso(cursoId, dados) {
  const { error } = await supabase.from("cursos").update(dados).eq("id", cursoId);
  if (error) throw error;
}

// Arquivar (não deletar): preserva o histórico de matrículas já feitas nesse
// curso. listarCursosPublico já filtra ativo=true, então um curso arquivado
// some do formulário público mas continua visível/editável no painel.
export async function arquivarCurso(cursoId) {
  const { error } = await supabase.from("cursos").update({ ativo: false }).eq("id", cursoId);
  if (error) throw error;
}

export async function reativarCurso(cursoId) {
  const { error } = await supabase.from("cursos").update({ ativo: true }).eq("id", cursoId);
  if (error) throw error;
}

export async function listarDisciplinasDoCurso(cursoId) {
  const { data, error } = await supabase
    .from("disciplinas")
    .select("*")
    .eq("curso_id", cursoId)
    .order("ordem");
  if (error) throw error;
  return data ?? [];
}

export async function listarTurmasDoGestor(cursoId) {
  let query = supabase
    .from("turmas")
    .select("id, nome, curso_id, unidade_id, ativa")
    .eq("ativa", true)
    .order("nome");
  if (cursoId) query = query.eq("curso_id", cursoId);
  const { data, error } = await query;
  if (error) throw error;
  return data ?? [];
}

export async function criarDisciplina({ cursoId, nome, descricao, ordem, cargaHoraria }) {
  const perfil = await meuPerfil();
  const { error } = await supabase.from("disciplinas").insert({
    tenant_id: perfil.tenant_id,
    curso_id: cursoId,
    nome,
    descricao: descricao || null,
    ordem: ordem ?? 0,
    carga_horaria: cargaHoraria ?? null,
  });
  if (error) throw error;
}

export async function atualizarDisciplina(disciplinaId, dados) {
  const { error } = await supabase.from("disciplinas").update(dados).eq("id", disciplinaId);
  if (error) throw error;
}

// Remove a disciplina e, em cascata, suas aulas (apagando também do Storage os
// arquivos de aula que tiverem sido enviados) — evita erro de chave estrangeira
// caso o banco não tenha ON DELETE CASCADE configurado nessa FK.
export async function removerDisciplina(disciplinaId) {
  const { data: aulas, error: erroAulas } = await supabase
    .from("aulas")
    .select("id, url_video")
    .eq("disciplina_id", disciplinaId);
  if (erroAulas) throw erroAulas;

  for (const aula of aulas ?? []) {
    if (aulaUsaArquivoStorage(aula.url_video)) {
      try { await removerArquivoConteudoCurso(aula.url_video); } catch (e) { console.error(e); }
    }
  }
  if ((aulas ?? []).length > 0) {
    const { error: erroDelAulas } = await supabase.from("aulas").delete().eq("disciplina_id", disciplinaId);
    if (erroDelAulas) throw erroDelAulas;
  }

  const { error } = await supabase.from("disciplinas").delete().eq("id", disciplinaId);
  if (error) throw error;
}

export async function listarAulasDaDisciplina(disciplinaId) {
  const { data, error } = await supabase
    .from("aulas")
    .select("*")
    .eq("disciplina_id", disciplinaId)
    .order("ordem");
  if (error) throw error;
  return data ?? [];
}

export async function criarAula({ disciplinaId, titulo, tipo, urlVideo, duracaoSeg, ordem, obrigatoria }) {
  const perfil = await meuPerfil();
  const { error } = await supabase.from("aulas").insert({
    tenant_id: perfil.tenant_id,
    disciplina_id: disciplinaId,
    titulo,
    tipo,
    url_video: urlVideo || null,
    duracao_seg: duracaoSeg ?? null,
    ordem: ordem ?? 0,
    obrigatoria: !!obrigatoria,
  });
  if (error) throw error;
}

export async function atualizarAula(aulaId, dados) {
  const { error } = await supabase.from("aulas").update(dados).eq("id", aulaId);
  if (error) throw error;
}

// urlVideoAtual: passado pelo chamador (que já tem a aula carregada) para que,
// se o conteúdo era um arquivo enviado ao Storage, ele seja removido também de lá.
export async function removerAula(aulaId, urlVideoAtual) {
  if (aulaUsaArquivoStorage(urlVideoAtual)) {
    try { await removerArquivoConteudoCurso(urlVideoAtual); } catch (e) { console.error(e); }
  }
  const { error } = await supabase.from("aulas").delete().eq("id", aulaId);
  if (error) throw error;
}

/* ---------------- CONTEÚDO DE AULA NO STORAGE (bucket "conteudo-cursos") ----------------
   O bucket precisa ser criado no painel do Supabase (leitura restrita a staff do
   tenant + alunos matriculados no curso; escrita restrita a staff), no mesmo
   padrão de segurança do bucket "documentos" (Fase 6) — não é possível criar
   buckets/policies a partir deste repo (sem migrations versionadas aqui).
   aulas.url_video não tem uma coluna separada para "tipo de fonte", então a
   convenção usada aqui é: valor começando com http(s) = link externo; qualquer
   outro valor = caminho dentro do bucket "conteudo-cursos". */
const BUCKET_CONTEUDO_CURSOS = "conteudo-cursos";

export function aulaUsaArquivoStorage(urlVideo) {
  return !!urlVideo && !/^https?:\/\//i.test(urlVideo);
}

// Envia o arquivo (vídeo/PDF) de uma aula para o Storage e devolve o caminho
// salvo (para ser gravado em aulas.url_video via criarAula/atualizarAula).
// Contrato canônico: {tenant_id}/{curso_id}/{arquivo}. Arquivos legados
// não são movidos automaticamente; continuam exigindo decisão operacional própria.
export async function enviarArquivoConteudoCurso({ tenantId, cursoId, file }) {
  if (!tenantId || !cursoId) throw new Error("Tenant e curso são obrigatórios para upload");
  const path = `${tenantId}/${cursoId}/${Date.now()}_${file.name}`;
  const { error } = await supabase.storage.from(BUCKET_CONTEUDO_CURSOS).upload(path, file, { upsert: false });
  if (error) throw error;
  return path;
}

// URL temporária (1h) para abrir/assistir um arquivo de aula enviado ao Storage.
export async function urlConteudoCurso(path) {
  const { data, error } = await supabase.storage.from(BUCKET_CONTEUDO_CURSOS).createSignedUrl(path, 3600);
  if (error) throw error;
  return data.signedUrl;
}

export async function removerArquivoConteudoCurso(path) {
  if (!path) return;
  const { error } = await supabase.storage.from(BUCKET_CONTEUDO_CURSOS).remove([path]);
  if (error) throw error;
}

// Pede o e-mail de ativação a partir do convite. Quem cria a identidade é o servidor
// (Edge Function ativar-convite): o cadastro público do Auth permanece desligado.
// A senha só é definida depois, na sessão aberta pelo e-mail (definirSenha).
export async function primeiroAcesso(email, convite) {
  const { data, error } = await supabase.functions.invoke("ativar-convite", { body: { email, convite } });
  if (error) {
    const corpo = await error.context?.json?.().catch(() => null);
    throw new Error(corpo?.erro || "ativacao indisponivel");
  }
  return data?.estado; // "confirmacao_enviada" | "confirmacao_pendente" | "conta_existente"
}

// Conclui o vínculo com a escola no primeiro login com e-mail confirmado. O convite
// fica guardado até aqui. Chamadas simultâneas compartilham a mesma tentativa.
let conclusaoEmCurso = null;
export function concluirConvitePendente() {
  conclusaoEmCurso ??= (async () => {
    const convite = convitePendente();
    if (!convite) return false;
    const { error } = await supabase.rpc("vincular_minha_conta", { p_convite: convite });
    if (error) {
      if (error.code === "42501") limparConvitePendente(); // recusa definitiva; falha de rede mantém
      throw error;
    }
    limparConvitePendente();
    return true;
  })().finally(() => { conclusaoEmCurso = null; });
  return conclusaoEmCurso;
}

// Conta criada por convite (marca gravada só pelo servidor, em app_metadata).
export async function contaVeioDeConvite() {
  const { data: { session } } = await supabase.auth.getSession();
  return session?.user?.app_metadata?.kora_convite === true;
}

// Convidado que já provou a posse do e-mail, mas ainda não definiu a própria senha.
export async function faltaDefinirSenha() {
  const { data: { session } } = await supabase.auth.getSession();
  return session?.user?.app_metadata?.kora_convite === true
    && session.user.user_metadata?.kora_senha_definida !== true;
}

export async function definirSenha(senha) {
  return supabase.auth.updateUser({ password: senha, data: { kora_senha_definida: true } });
}

// Converter lead em aluno matriculado
export async function converterLead(lead, tenantId, cursoId, turmaId = null) {
  const { data: novoAluno, error: e1 } = await supabase
    .from("usuarios")
    .insert({
      tenant_id: tenantId,
      perfil: "aluno",
      nome: lead.nome,
      email: lead.email,
      telefone: lead.telefone,
      tem_necessidade_especifica: lead.tem_necessidade_especifica ?? false,
      necessidades_especificas: lead.necessidades_especificas ?? null,
    })
    .select()
    .single();
  if (e1) throw e1;

  const { error: e2 } = await supabase.from("matriculas").insert({
    tenant_id: tenantId,
    usuario_id: novoAluno.id,
    curso_id: lead?.curso_id ?? cursoId,
    turma_id: turmaId,
    unidade_id: lead?.unidade_id ?? null,
    origem: "self_service",
  });
  if (e2) throw e2;

  const { error: e3 } = await supabase
    .from("leads")
    .update({ situacao: "convertido" })
    .eq("id", lead.id);
  if (e3) throw e3;

  return novoAluno;
}

/* ---------------- TENANT (white-label) ---------------- */

export async function obterTenantPublico(slug) {
  const { data, error } = await supabase.rpc("obter_tenant_publico", { p_slug: slug });
  if (error) throw error;
  return data; // jsonb ou null
}

export async function meuTenant() {
  const { data, error } = await supabase
    .from("tenants")
    .select("id, nome, slug, logo_url, config")
    .single();
  if (error) throw error;
  return data;
}

export async function salvarConfigTenant({ nome, logo_url, config }) {
  const atual = await meuTenant();
  const { error } = await supabase
    .from("tenants")
    .update({
      nome: nome ?? atual.nome,
      logo_url: logo_url ?? atual.logo_url,
      config: { ...(atual.config || {}), ...(config || {}) },
    })
    .eq("id", atual.id);
  if (error) throw error;
}


/* ---------------- UNIDADES / POLOS ---------------- */

export async function listarUnidades() {
  const { data, error } = await supabase
    .from("unidades")
    .select("id, nome, cidade, estado, pais, ativo")
    .order("nome");
  if (error) throw error;
  return data ?? [];
}

export async function criarUnidade({ nome, cidade, estado, pais = "BR" }) {
  const perfil = await meuPerfil();
  const { error } = await supabase.from("unidades").insert({
    tenant_id: perfil.tenant_id, nome, cidade, estado, pais,
  });
  if (error) throw error;
}

export async function alternarUnidade(unidadeId, ativo) {
  const { error } = await supabase.from("unidades").update({ ativo }).eq("id", unidadeId);
  if (error) throw error;
}

export async function listarUnidadesPublico(tenantId) {
  const { data, error } = await supabase.rpc("listar_unidades_publico", { p_tenant_id: tenantId });
  if (error) throw error;
  return data ?? [];
}

/* ---------------- CONTRATO DE MATRICULA ---------------- */

export async function contratoAtivo() {
  const { data, error } = await supabase
    .from("contratos")
    .select("id, corpo_md, versao, ativo")
    .eq("ativo", true)
    .order("versao", { ascending: false })
    .limit(1)
    .maybeSingle();
  if (error) throw error;
  return data ?? null;
}

export async function salvarContrato(corpo_md) {
  const perfil = await meuPerfil();

  const { data: atual } = await supabase
    .from("contratos")
    .select("versao")
    .order("versao", { ascending: false })
    .limit(1)
    .maybeSingle();
  const novaVersao = (Number(atual?.versao) || 0) + 1;

  const { error: errDesativar } = await supabase
    .from("contratos")
    .update({ ativo: false })
    .eq("tenant_id", perfil.tenant_id)
    .eq("ativo", true);
  if (errDesativar) throw errDesativar;

  const { error: errInserir } = await supabase.from("contratos").insert({
    tenant_id: perfil.tenant_id,
    corpo_md,
    versao: novaVersao,
    ativo: true,
  });
  if (errInserir) throw errInserir;
}

/* ---------------- ACEITES (CONTRATO / LGPD) ---------------- */

export async function registrarAceite({ tipo, contratoId, versao, hash, matriculaId }) {
  const perfil = await meuPerfil();
  const { error } = await supabase.from("aceites").insert({
    tenant_id: perfil.tenant_id,
    usuario_id: perfil.id,
    tipo,
    contrato_id: contratoId ?? null,
    matricula_id: matriculaId ?? null,
    versao: String(versao),
    hash_conteudo: hash,
    user_agent: navigator.userAgent,
  });
  // Ignora erro de duplicidade (constraint unique de aceite ja registrado)
  if (error && error.code !== "23505") throw error;
}

export async function meusAceites() {
  const perfil = await meuPerfil();
  const { data, error } = await supabase
    .from("aceites")
    .select("id, tipo, versao, contrato_id, aceito_em")
    .eq("usuario_id", perfil.id)
    .order("aceito_em", { ascending: false });
  if (error) throw error;
  return data ?? [];
}

/* ---------------- DOCUMENTOS ---------------- */

export async function enviarDocumento({ usuarioId, tenantId, matriculaId, tipo, file }) {
  const path = `${tenantId}/${usuarioId}/${Date.now()}_${file.name}`;
  const { error: errUpload } = await supabase.storage
    .from("documentos")
    .upload(path, file, { upsert: false });
  if (errUpload) throw errUpload;

  const { error } = await supabase.from("documentos").insert({
    tenant_id: tenantId,
    usuario_id: usuarioId,
    matricula_id: matriculaId ?? null,
    tipo,
    nome_arquivo: file.name,
    storage_path: path,
    situacao: "pendente",
    motivo: null,
  });
  if (error) throw error;
}

export async function meusDocumentos(usuarioId) {
  const { data, error } = await supabase
    .from("documentos")
    .select("id, tipo, nome_arquivo, storage_path, situacao, motivo, created_at")
    .eq("usuario_id", usuarioId)
    .order("created_at", { ascending: false });
  if (error) throw error;
  return data ?? [];
}

export async function documentosDoTenant() {
  const { data, error } = await supabase
    .from("documentos")
    .select("id, tipo, nome_arquivo, storage_path, situacao, motivo, created_at, usuario:usuarios(id, nome, email)")
    .order("created_at", { ascending: false });
  if (error) throw error;
  const ordem = { pendente: 0, reprovado: 1, aprovado: 2 };
  return (data ?? []).slice().sort((a, b) => (ordem[a.situacao] ?? 9) - (ordem[b.situacao] ?? 9));
}

export async function avaliarDocumento(id, situacao, motivo) {
  const { error } = await supabase
    .from("documentos")
    .update({ situacao, motivo: motivo ?? null })
    .eq("id", id);
  if (error) throw error;
}

export async function urlDocumento(storage_path) {
  const { data, error } = await supabase.storage
    .from("documentos")
    .createSignedUrl(storage_path, 300);
  if (error) throw error;
  return data.signedUrl;
}

/* ---------------- CHAMADOS (documentos e material pedagógico) ---------------- */

// Cria um chamado (solicitação) do usuário logado. O prazo de resposta é
// calculado no banco a partir de tenants.config.sla_chamados_horas por tipo.
export async function criarChamado({ tipo, assunto, detalhes, unidadeId }) {
  const perfil = await meuPerfil();
  const { data: prazo, error: ePrazo } = await supabase.rpc("calcular_prazo_chamado", {
    p_tenant_id: perfil.tenant_id,
    p_tipo: tipo,
  });
  if (ePrazo) throw ePrazo;

  const { data, error } = await supabase
    .from("chamados")
    .insert({
      tenant_id: perfil.tenant_id,
      unidade_id: unidadeId ?? null,
      solicitante_id: perfil.id,
      tipo,
      assunto,
      detalhes: detalhes || null,
      situacao: "aberto",
      prazo_resposta: prazo,
    })
    .select()
    .single();
  if (error) throw error;
  return data;
}

// Chamados do usuário logado (RLS já restringe aos próprios).
export async function meusChamados() {
  const { data, error } = await supabase
    .from("chamados")
    .select("id, tipo, assunto, detalhes, situacao, prazo_resposta, respondido_em, created_at")
    .order("created_at", { ascending: false });
  if (error) throw error;
  return data ?? [];
}

// Chamados do tenant (staff), ordenados por urgência (prazo mais próximo primeiro).
export async function listarChamados({ tipo, situacao } = {}) {
  let query = supabase
    .from("chamados")
    .select("id, tipo, assunto, detalhes, situacao, prazo_resposta, respondido_em, respondido_por, created_at, unidade_id, solicitante:usuarios!chamados_solicitante_id_fkey(id, nome, email)")
    .order("prazo_resposta", { ascending: true });
  if (tipo) query = query.eq("tipo", tipo);
  if (situacao) query = query.eq("situacao", situacao);
  const { data, error } = await query;
  if (error) throw error;
  return data ?? [];
}

export async function atualizarSituacaoChamado(chamadoId, situacao) {
  const perfil = await meuPerfil();
  const patch = { situacao };
  if (situacao === "respondido" || situacao === "fechado") {
    patch.respondido_em = new Date().toISOString();
    patch.respondido_por = perfil.id;
  }
  const { error } = await supabase.from("chamados").update(patch).eq("id", chamadoId);
  if (error) throw error;
}

export async function mensagensDoChamado(chamadoId) {
  const { data, error } = await supabase
    .from("chamados_mensagens")
    .select("id, mensagem, created_at, autor:usuarios(id, nome)")
    .eq("chamado_id", chamadoId)
    .order("created_at", { ascending: true });
  if (error) throw error;
  return data ?? [];
}

export async function enviarMensagemChamado(chamadoId, mensagem) {
  const perfil = await meuPerfil();
  const { error } = await supabase.from("chamados_mensagens").insert({
    tenant_id: perfil.tenant_id,
    chamado_id: chamadoId,
    autor_id: perfil.id,
    mensagem,
  });
  if (error) throw error;
}

/* ---------------- RH (colaboradores) ---------------- */

// Lista colaboradores. Se souPerfilGestor=true, inclui salario (tabela completa);
// senao usa a view colaboradores_sem_salario, que nao possui a coluna salario_centavos.
export async function listarColaboradores({ souPerfilGestor, unidadeId, busca } = {}) {
  const tabela = souPerfilGestor ? "colaboradores" : "colaboradores_sem_salario";
  let query = supabase
    .from(tabela)
    .select("*")
    .order("nome", { ascending: true })
    .limit(300);
  if (unidadeId) query = query.eq("unidade_id", unidadeId);
  if (busca) query = query.ilike("nome", `%${busca}%`);
  const { data, error } = await query;
  if (error) throw error;
  return data ?? [];
}

export async function criarColaborador(dados) {
  const { data, error } = await supabase.from("colaboradores").insert(dados).select().single();
  if (error) throw error;
  return data;
}

export async function atualizarColaborador(id, dados) {
  const { data, error } = await supabase.from("colaboradores").update(dados).eq("id", id).select().single();
  if (error) throw error;
  return data;
}

export async function desligarColaborador(id, dataDesligamento) {
  const { data, error } = await supabase
    .from("colaboradores")
    .update({ situacao: "desligado", data_desligamento: dataDesligamento })
    .eq("id", id)
    .select()
    .single();
  if (error) throw error;
  return data;
}

export async function reativarColaborador(id) {
  const { data, error } = await supabase
    .from("colaboradores")
    .update({ situacao: "ativo", data_desligamento: null })
    .eq("id", id)
    .select()
    .single();
  if (error) throw error;
  return data;
}

/* ---------------- TURMAS / PROFESSORES / CHAMADA / FREQUENCIA ---------------- */

// Atribuições canônicas professor–turma–disciplina (SC-004). Leitura sujeita à
// RLS atribuicoes_staff_all (gestão do próprio tenant); escrita só pelas RPCs.
export async function listarAtribuicoesProfessor() {
  const { data, error } = await supabase
    .from("atribuicoes_academicas_professor")
    .select("id, professor_id, turma_id, disciplina_id, created_at, professor:usuarios(id, nome), turma:turmas(id, nome), disciplina:disciplinas(id, nome)")
    .eq("ativo", true)
    .order("created_at", { ascending: false });
  if (error) throw error;
  return data ?? [];
}

// Professores ativos do tenant, para o dropdown de atribuição.
export async function listarProfessores() {
  const { data, error } = await supabase
    .from("usuarios")
    .select("id, nome, email")
    .eq("perfil", "professor")
    .eq("ativo", true)
    .order("nome");
  if (error) throw error;
  return data ?? [];
}

// Turmas ativas do tenant (com o curso, para listar as disciplinas válidas).
export async function listarTurmasAtivas() {
  const { data, error } = await supabase
    .from("turmas")
    .select("id, nome, curso_id")
    .eq("ativa", true)
    .order("nome");
  if (error) throw error;
  return data ?? [];
}

export async function criarAtribuicaoProfessor({ professorId, turmaId, disciplinaId }) {
  const { data, error } = await supabase.rpc("create_teacher_assignment", {
    p_teacher_user_id: professorId,
    p_class_id: turmaId,
    p_subject_id: disciplinaId,
  });
  if (error) throw error;
  return data;
}

// Revoga (ativo=false, revoked_at) sem apagar o histórico.
export async function revogarAtribuicaoProfessor(atribuicaoId) {
  const { data, error } = await supabase.rpc("revoke_teacher_assignment", {
    p_assignment_id: atribuicaoId,
  });
  if (error) throw error;
  if (data !== true) {
    const naoRevogada = new Error("atribuição não encontrada ou já revogada");
    naoRevogada.code = "KORA_NAO_REVOGADA";
    throw naoRevogada;
  }
  return true;
}

/* ---------------- SC-005: ANO / PERÍODOS LETIVOS E TURMAS (PR-PILOT-01) ----------------
   Leitura sujeita à RLS da migration 053 (somente a gestão da própria escola).
   Escrita só pelas RPCs criar_ano_letivo, criar_periodo_letivo,
   alterar_situacao_ano_letivo e criar_turma: o banco deriva a escola da sessão
   e valida datas, sobreposição, ordem e vínculos. Criar turma não atribui
   professor: isso continua em criarAtribuicaoProfessor (SC-004). */
export async function listarAnosLetivos() {
  const { data, error } = await supabase
    .from("anos_letivos")
    .select("id, nome, data_inicio, data_fim, regime, oferta, situacao")
    .order("data_inicio", { ascending: false });
  if (error) throw error;
  return data ?? [];
}

export async function listarPeriodosLetivos(anoLetivoId) {
  const { data, error } = await supabase
    .from("periodos_letivos")
    .select("id, ordem, nome, data_inicio, data_fim")
    .eq("ano_letivo_id", anoLetivoId)
    .order("ordem");
  if (error) throw error;
  return data ?? [];
}

export async function criarAnoLetivo({ nome, dataInicio, dataFim, regime, oferta }) {
  const { data, error } = await supabase.rpc("criar_ano_letivo", {
    p_nome: nome,
    p_data_inicio: dataInicio,
    p_data_fim: dataFim,
    p_regime: regime,
    p_oferta: oferta,
  });
  if (error) throw error;
  return data;
}

// Correções só com o ano em planejamento (o banco revalida tudo e recusa depois).
export async function corrigirAnoLetivo({ anoLetivoId, nome, dataInicio, dataFim, regime, oferta }) {
  const { data, error } = await supabase.rpc("corrigir_ano_letivo", {
    p_ano_letivo_id: anoLetivoId,
    p_nome: nome,
    p_data_inicio: dataInicio,
    p_data_fim: dataFim,
    p_regime: regime,
    p_oferta: oferta,
  });
  if (error) throw error;
  return data === true;
}

export async function corrigirPeriodoLetivo({ periodoId, nome, dataInicio, dataFim }) {
  const { data, error } = await supabase.rpc("corrigir_periodo_letivo", {
    p_periodo_id: periodoId,
    p_nome: nome,
    p_data_inicio: dataInicio,
    p_data_fim: dataFim,
  });
  if (error) throw error;
  return data === true;
}

export async function criarPeriodoLetivo({ anoLetivoId, ordem, nome, dataInicio, dataFim }) {
  const { data, error } = await supabase.rpc("criar_periodo_letivo", {
    p_ano_letivo_id: anoLetivoId,
    p_ordem: ordem,
    p_nome: nome,
    p_data_inicio: dataInicio,
    p_data_fim: dataFim,
  });
  if (error) throw error;
  return data;
}

export async function alterarSituacaoAnoLetivo(anoLetivoId, situacao) {
  const { data, error } = await supabase.rpc("alterar_situacao_ano_letivo", {
    p_ano_letivo_id: anoLetivoId,
    p_situacao: situacao,
  });
  if (error) throw error;
  return data === true;
}

export async function listarTurmasDoAnoLetivo(anoLetivoId) {
  const { data, error } = await supabase
    .from("turmas")
    .select("id, nome, ativa, max_alunos, data_inicio, data_fim, curso:cursos!turmas_curso_tenant_fk_sc003(id, nome), unidade:unidades!turmas_unidade_tenant_fk_sc003(id, nome)")
    .eq("ano_letivo_id", anoLetivoId)
    .order("nome");
  if (error) throw error;
  return data ?? [];
}

export async function criarTurma({ anoLetivoId, cursoId, unidadeId, nome, maxAlunos, dataInicio, dataFim }) {
  const { data, error } = await supabase.rpc("criar_turma", {
    p_ano_letivo_id: anoLetivoId,
    p_curso_id: cursoId,
    p_unidade_id: unidadeId,
    p_nome: nome,
    p_max_alunos: maxAlunos === "" || maxAlunos == null ? null : Number(maxAlunos),
    p_data_inicio: dataInicio || null,
    p_data_fim: dataFim || null,
  });
  if (error) throw error;
  return data;
}

// Opções de chamada do usuário logado (uma por turma+disciplina).
// Gestor/super_admin: todas as turmas ativas do tenant (1ª disciplina do curso).
// Professor: somente as atribuições canônicas ativas (my_teacher_assignments).
export async function minhasTurmasParaChamada() {
  const perfil = await meuPerfil();
  const souStaffGestor = perfil?.perfil === "gestor" || perfil?.perfil === "super_admin";

  if (souStaffGestor) {
    const { data, error } = await supabase
      .from("turmas")
      .select("id, nome, curso:cursos!turmas_curso_tenant_fk_sc003(id, nome, disciplinas!disciplinas_curso_tenant_fk_sc003(id, nome, ordem))")
      .eq("ativa", true)
      .order("nome");
    if (error) throw error;
    return opcoesDoGestor(data);
  }

  const { data, error } = await supabase.rpc("my_teacher_assignments");
  if (error) throw error;
  return opcoesDoProfessor(data);
}

export async function criarRegistroAula({ turmaId, disciplinaId, dataAula, tipo, ambiente, observacao }) {
  const perfil = await meuPerfil();
  const { data, error } = await supabase
    .from("registros_aula")
    .insert({
      tenant_id: perfil.tenant_id,
      turma_id: turmaId,
      disciplina_id: disciplinaId,
      professor_id: perfil.id,
      data_aula: dataAula,
      tipo,
      ambiente: ambiente || null,
      observacao: observacao || null,
    })
    .select()
    .single();
  if (error) throw error;
  return data;
}

// Alunos da chamada do PROFESSOR: só pela atribuição canônica
// (teacher_assignment_roster), pois a RLS de matriculas não libera professor.
// Lista vazia + atribuição fora de my_teacher_assignments => revogada/inativa.
export async function alunosDaAtribuicao({ atribuicaoId, turmaId, disciplinaId }) {
  const { data, error } = await supabase.rpc("teacher_assignment_roster", { p_assignment_id: atribuicaoId });
  if (error) throw error;
  const alunos = alunosDaRoster(data, { turmaId, disciplinaId });
  if (alunos.length === 0 && !(await atribuicaoAtiva(atribuicaoId))) {
    const inativa = new Error("atribuição revogada ou inativa");
    inativa.code = "KORA_ATRIBUICAO_INATIVA";
    throw inativa;
  }
  return alunos;
}

export async function atribuicaoAtiva(atribuicaoId) {
  const { data, error } = await supabase.rpc("my_teacher_assignments");
  if (error) throw error;
  return (data ?? []).some((a) => String(a.assignment_id) === String(atribuicaoId));
}

// Alunos da chamada do GESTOR (RLS de staff em matriculas).
export async function alunosDaTurma(turmaId) {
  const { data, error } = await supabase
    .from("matriculas")
    .select("usuario:usuarios!matriculas_usuario_tenant_fk_sc003(id, nome)")
    .eq("turma_id", turmaId)
    .eq("situacao", "ativa");
  if (error) throw error;
  return (data ?? [])
    .map((m) => m.usuario)
    .filter(Boolean)
    .sort((a, b) => a.nome.localeCompare(b.nome, "pt-BR"));
}

// listaPresencas: [{ usuario_id, situacao }, ...]
export async function lancarPresencas(registroAulaId, listaPresencas) {
  const perfil = await meuPerfil();
  const registros = (listaPresencas ?? []).map((p) => ({
    tenant_id: perfil.tenant_id,
    registro_aula_id: registroAulaId,
    usuario_id: p.usuario_id,
    situacao: p.situacao,
  }));
  const { data, error } = await supabase
    .from("presencas")
    .upsert(registros, { onConflict: "registro_aula_id,usuario_id" })
    .select("id, usuario_id");
  if (error) throw error;
  // Nunca confirmar o que o banco não devolveu como gravado.
  const conferencia = conferirPresencasSalvas(registros, data);
  if (!conferencia.ok) {
    const incompleta = new Error(`presenças gravadas ${conferencia.gravadas}/${conferencia.enviadas}`);
    incompleta.code = "KORA_PRESENCAS_INCOMPLETAS";
    throw incompleta;
  }
  return conferencia;
}

export async function historicoAulasTurma(turmaId) {
  const { data, error } = await supabase
    .from("registros_aula")
    .select("id, data_aula, tipo, ambiente, observacao, presencas!presencas_registro_tenant_fk_sc003(situacao)")
    .eq("turma_id", turmaId)
    .order("data_aula", { ascending: false })
    .limit(50);
  if (error) throw error;
  return data ?? [];
}

// Enriquece a frequencia_consolidada com nome de turma/disciplina (a view so tem os ids).
async function enriquecerFrequencia(linhas) {
  const turmaIds = [...new Set(linhas.map((l) => l.turma_id).filter(Boolean))];
  const disciplinaIds = [...new Set(linhas.map((l) => l.disciplina_id).filter(Boolean))];

  const [turmasRes, disciplinasRes] = await Promise.all([
    turmaIds.length ? supabase.from("turmas").select("id, nome").in("id", turmaIds) : Promise.resolve({ data: [] }),
    disciplinaIds.length ? supabase.from("disciplinas").select("id, nome").in("id", disciplinaIds) : Promise.resolve({ data: [] }),
  ]);

  const turmaPorId = Object.fromEntries((turmasRes.data ?? []).map((t) => [t.id, t.nome]));
  const disciplinaPorId = Object.fromEntries((disciplinasRes.data ?? []).map((d) => [d.id, d.nome]));

  return linhas.map((l) => ({
    ...l,
    turma_nome: turmaPorId[l.turma_id] ?? "Turma",
    disciplina_nome: disciplinaPorId[l.disciplina_id] ?? "Disciplina",
  }));
}

export async function minhaFrequencia() {
  const perfil = await meuPerfil();
  const { data, error } = await supabase
    .from("frequencia_consolidada")
    .select("*")
    .eq("usuario_id", perfil.id);
  if (error) throw error;
  return enriquecerFrequencia(data ?? []);
}

export async function frequenciaDoAluno(usuarioId) {
  const { data, error } = await supabase
    .from("frequencia_consolidada")
    .select("*")
    .eq("usuario_id", usuarioId);
  if (error) throw error;
  return data ?? [];
}

/* ---------------- FINANCEIRO (titulos) ---------------- */

// Titulos do aluno logado (RLS garante que retorna apenas os proprios).
export async function meusTitulos() {
  const { data, error } = await supabase
    .from("titulos")
    .select("id, descricao, valor_centavos, data_vencimento, data_pagamento, situacao, forma_pagamento, observacao")
    .order("data_vencimento", { ascending: true });
  if (error) throw error;
  return data ?? [];
}

// Titulos do tenant (staff). RLS restringe ao tenant do usuario.
export async function listarTitulos({ situacao, busca } = {}) {
  let query = supabase
    .from("titulos")
    .select("id, descricao, valor_centavos, data_vencimento, data_pagamento, situacao, forma_pagamento, observacao, usuario_id, matricula_id, aluno:usuarios!titulos_usuario_id_fkey(id, nome, email)")
    .order("data_vencimento", { ascending: true })
    .limit(300);
  if (situacao) query = query.eq("situacao", situacao);
  const { data, error } = await query;
  if (error) throw error;
  let lista = data ?? [];
  const termo = (busca ?? "").trim().toLowerCase();
  if (termo) {
    lista = lista.filter((t) => (t.aluno?.nome ?? "").toLowerCase().includes(termo));
  }
  return lista;
}

// Solicita a cobrança Pix no backend seguro; o frontend nunca recebe credenciais do PSP.
export async function gerarPixTitulo(tituloId) {
  const { data, error } = await supabase.functions.invoke("pix-create", {
    body: { tituloId },
  });
  if (error) throw error;
  if (data?.erro) throw new Error(data.erro);
  return data;
}

// Consulta as cobranças Pix do usuário logado. A RLS da migration 016 restringe os títulos próprios.
export async function meusPix() {
  const { data, error } = await supabase
    .from("pix_cobrancas")
    .select("id, titulo_id, txid, location, pix_copia_e_cola, situacao, valor_centavos, expira_em, paga_em")
    .order("created_at", { ascending: false });
  if (error) throw error;
  return data ?? [];
}

// Gera N titulos de mensalidade em um unico insert.
export async function gerarMensalidades({ matriculaId, usuarioId, tenantId, cursoNome, valorCentavos, parcelas, diaVencimento, primeiraCompetencia }) {
  const n = Number(parcelas) || 0;
  const dia = Number(diaVencimento) || 1;
  // primeiraCompetencia no formato "AAAA-MM" (input type="month").
  const [anoBase, mesBase] = String(primeiraCompetencia).split("-").map((v) => parseInt(v, 10));
  const registros = [];
  for (let k = 0; k < n; k++) {
    const d = new Date(anoBase, mesBase - 1 + k, 1);
    const ano = d.getFullYear();
    const mes = d.getMonth(); // 0-11
    const ultimoDia = new Date(ano, mes + 1, 0).getDate();
    const diaFinal = Math.min(dia, ultimoDia);
    const venc = `${ano}-${String(mes + 1).padStart(2, "0")}-${String(diaFinal).padStart(2, "0")}`;
    registros.push({
      usuario_id: usuarioId,
      tenant_id: tenantId,
      matricula_id: matriculaId,
      descricao: `Mensalidade ${k + 1}/${n} — ${cursoNome}`,
      valor_centavos: valorCentavos,
      data_vencimento: venc,
      situacao: "aberto",
    });
  }
  const { data, error } = await supabase.from("titulos").insert(registros).select();
  if (error) throw error;
  return data ?? [];
}

export async function criarTituloAvulso({ usuarioId, tenantId, matriculaId, descricao, valorCentavos, dataVencimento }) {
  const { data, error } = await supabase
    .from("titulos")
    .insert([{
      usuario_id: usuarioId,
      tenant_id: tenantId,
      matricula_id: matriculaId ?? null,
      descricao,
      valor_centavos: valorCentavos,
      data_vencimento: dataVencimento,
      situacao: "aberto",
    }])
    .select()
    .single();
  if (error) throw error;
  return data;
}

// Baixa manual: marca como pago com a data de hoje.
export async function darBaixaTitulo(tituloId, formaPagamento) {
  const hoje = new Date().toISOString().slice(0, 10);
  const { data, error } = await supabase
    .from("titulos")
    .update({ situacao: "pago", data_pagamento: hoje, forma_pagamento: formaPagamento })
    .eq("id", tituloId)
    .select()
    .single();
  if (error) throw error;
  return data;
}

export async function cancelarTitulo(tituloId, observacao) {
  const { data, error } = await supabase
    .from("titulos")
    .update({ situacao: "cancelado", observacao: observacao ?? null })
    .eq("id", tituloId)
    .select()
    .single();
  if (error) throw error;
  return data;
}

/* ---------------- PAINEL DE PRIORIDADES DO DIA ---------------- */
export async function prioridadesDoDia(unidadeId = null) {
  const { data, error } = await supabase.rpc("prioridades_do_dia", {
    p_unidade_id: unidadeId || null,
  });
  if (error) throw error;
  return data ?? [];
}

/* ---------------- AVALIACOES E PROVAS (FASE 19) ---------------- */
export async function avaliacoesDisponiveisAluno() {
  const { data, error } = await supabase.rpc("avaliacoes_disponiveis_aluno");
  if (error) throw error;
  return data ?? [];
}

export async function iniciarTentativaAvaliacao(avaliacaoId, matriculaId) {
  const { data, error } = await supabase.rpc("iniciar_tentativa_avaliacao", {
    p_avaliacao_id: avaliacaoId,
    p_matricula_id: matriculaId,
  });
  if (error) throw error;
  return data;
}

export async function enviarTentativaAvaliacao(tentativaId, respostas) {
  const { data, error } = await supabase.rpc("enviar_tentativa_avaliacao", {
    p_tentativa_id: tentativaId,
    p_respostas: respostas,
  });
  if (error) throw error;
  return data;
}

export async function listarQuestoesDisciplina(disciplinaId) {
  const camposBase = "id, disciplina_id, enunciado, tipo, dificuldade, alternativas, resposta_correta, pontos, ativa";
  const camposComResposta = `${camposBase}, resposta_esperada`;
  const consulta = (campos) => supabase
    .from("questoes")
    .select(campos)
    .eq("disciplina_id", disciplinaId)
    .order("created_at", { ascending: false });

  let { data, error } = await consulta(camposComResposta);
  if (error && /resposta_esperada|column/i.test(error.message || "")) {
    ({ data, error } = await consulta(camposBase));
    data = (data ?? []).map((questao) => ({ ...questao, resposta_esperada: null }));
  }
  if (error) throw error;
  return data ?? [];
}

// SC-011 (PILOT-READINESS-01): o professor só cria questão com criado_por e sem
// RETURNING no mesmo comando; ver src/lib/questoes.js.
export async function criarQuestao(dados) {
  return inserirQuestao(supabase, dados);
}

export async function listarAvaliacoesDisciplina(disciplinaId) {
  const { data, error } = await supabase
    .from("avaliacoes")
    .select("id, curso_id, disciplina_id, turma_id, titulo, descricao, situacao, modo_aplicacao, regra_liberacao, intervalo_dias, tentativas_permitidas, nota_minima, expira_em_dias, quantidade_questoes, disponivel_em, avaliacao_questoes!avaliacao_questoes_avaliacao_tenant_fk_sc003(questao_id, ordem)")
    .eq("disciplina_id", disciplinaId)
    .order("created_at", { ascending: false });
  if (error) throw error;
  return data ?? [];
}

export async function criarAvaliacao({ tenantId, cursoId, disciplinaId, turmaId, titulo, descricao, modoAplicacao, regraLiberacao, intervaloDias, tentativasPermitidas, notaMinima, expiraEmDias, quantidadeQuestoes, disponivelEm, criadoPor }) {
  const { data, error } = await supabase.from("avaliacoes").insert({
    tenant_id: tenantId,
    curso_id: cursoId,
    disciplina_id: disciplinaId,
    turma_id: turmaId || null,
    titulo,
    descricao: descricao || null,
    modo_aplicacao: modoAplicacao,
    regra_liberacao: regraLiberacao,
    intervalo_dias: Number(intervaloDias) || 0,
    tentativas_permitidas: Number(tentativasPermitidas) || 1,
    nota_minima: Number(notaMinima) || 60,
    expira_em_dias: expiraEmDias ? Number(expiraEmDias) : null,
    quantidade_questoes: quantidadeQuestoes ? Number(quantidadeQuestoes) : null,
    disponivel_em: disponivelEm || null,
    criado_por: criadoPor || null,
  }).select().single();
  if (error) throw error;
  return data;
}

export async function vincularQuestoesAvaliacao(avaliacaoId, questoes) {
  const registros = (questoes ?? []).map((questaoId, index) => ({ avaliacao_id: avaliacaoId, questao_id: questaoId, ordem: index }));
  const { error: limparError } = await supabase.from("avaliacao_questoes").delete().eq("avaliacao_id", avaliacaoId);
  if (limparError) throw limparError;
  if (registros.length === 0) return [];
  const { data, error } = await supabase.from("avaliacao_questoes").insert(registros).select();
  if (error) throw error;
  return data ?? [];
}

export async function atualizarSituacaoAvaliacao(avaliacaoId, situacao) {
  const { data, error } = await supabase.from("avaliacoes").update({ situacao }).eq("id", avaliacaoId).select().single();
  if (error) throw error;
  return data;
}

// Compatibilidade com o contrato inicial do sprint. O produto usa o schema
// versionado em português (questoes/avaliacoes), por isso estes wrappers
// traduzem os nomes sem criar tabelas paralelas em inglês.
export async function listarQuestoes({ disciplinaId, tipo, busca } = {}) {
  const camposBase = "id, tenant_id, disciplina_id, enunciado, tipo, dificuldade, alternativas, resposta_correta, pontos, ativa";
  const camposComResposta = `${camposBase}, resposta_esperada`;
  const consulta = (campos) => {
    let query = supabase.from("questoes").select(campos).eq("ativa", true);
    if (disciplinaId) query = query.eq("disciplina_id", disciplinaId);
    if (tipo) query = query.eq("tipo", tipo);
    if (busca) query = query.ilike("enunciado", `%${busca}%`);
    return query.order("created_at", { ascending: false });
  };

  let { data, error } = await consulta(camposComResposta);
  if (error && /resposta_esperada|column/i.test(error.message || "")) {
    ({ data, error } = await consulta(camposBase));
    data = (data ?? []).map((questao) => ({ ...questao, resposta_esperada: null }));
  }
  if (error) throw error;
  return data ?? [];
}

export async function obterQuestao(questaoId) {
  const { data, error } = await supabase
    .from("questoes")
    .select("id, tenant_id, disciplina_id, enunciado, tipo, dificuldade, alternativas, resposta_correta, pontos, ativa, resposta_esperada")
    .eq("id", questaoId)
    .single();
  if (error && /resposta_esperada|column/i.test(error.message || "")) {
    const legado = await supabase.from("questoes").select("id, tenant_id, disciplina_id, enunciado, tipo, dificuldade, alternativas, resposta_correta, pontos, ativa").eq("id", questaoId).single();
    if (legado.error) throw legado.error;
    return { ...legado.data, resposta_esperada: null };
  }
  if (error) throw error;
  return data;
}

export async function deletarQuestao(questaoId) {
  const { data, error } = await supabase
    .from("questoes")
    .update({ ativa: false })
    .eq("id", questaoId)
    .select()
    .single();
  if (error) throw error;
  return data;
}

export async function criarQuiz({ tenantId, cursoId, disciplinaId, turmaId, titulo, descricao, criadoPor, questaoIds = [], modoAplicacao = "presencial", regraLiberacao = "manual", intervaloDias = 0, tentativasPermitidas = 1, notaMinima = 60, expiraEmDias, disponivelEm }) {
  const avaliacao = await criarAvaliacao({
    tenantId,
    cursoId,
    disciplinaId,
    turmaId,
    titulo,
    descricao,
    modoAplicacao,
    regraLiberacao,
    intervaloDias,
    tentativasPermitidas,
    notaMinima,
    expiraEmDias,
    quantidadeQuestoes: questaoIds.length || null,
    disponivelEm,
    criadoPor,
  });
  if (questaoIds.length > 0) await vincularQuestoesAvaliacao(avaliacao.id, questaoIds);
  return avaliacao;
}

export async function tentativasAvaliacao(avaliacaoId) {
  const { data, error } = await supabase
    .from("avaliacao_tentativas")
    .select("id, avaliacao_id, matricula_id, usuario_id, numero_tentativa, situacao, iniciada_em, enviada_em, nota, nota_maxima, percentual, aprovada, avaliacao_respostas!respostas_tentativa_tenant_fk_sc003(id, questao_id, resposta_texto, alternativa_id, pontos_obtidos, corrigida, comentario)")
    .eq("avaliacao_id", avaliacaoId)
    .order("created_at", { ascending: false });
  if (error) throw error;
  return data ?? [];
}

export async function corrigirRespostaAvaliacao(respostaId, pontos, comentario) {
  const { data, error } = await supabase.rpc("corrigir_resposta_avaliacao", {
    p_resposta_id: respostaId,
    p_pontos: pontos,
    p_comentario: comentario || null,
  });
  if (error) throw error;
  return data;
}
/* ---------------- PROFESSOR (turmas, materiais, avisos) ---------------- */

// Atribuições ativas do professor logado (uma por turma+disciplina), usadas em
// Materiais, Avisos e Avaliações. Fonte: my_teacher_assignments (SC-004).
export async function minhasTurmasProfessor() {
  const { data, error } = await supabase.rpc("my_teacher_assignments");
  if (error) throw error;
  return opcoesDoProfessor(data);
}

export async function materiaisDaTurma(turmaId) {
  const { data, error } = await supabase
    .from("materiais_professor")
    .select("id, tipo, titulo, descricao, url, disciplina_id, created_at")
    .eq("turma_id", turmaId)
    .order("created_at", { ascending: false });
  if (error) throw error;
  return data ?? [];
}

export async function publicarMaterial({ turmaId, disciplinaId, tipo, titulo, descricao, url }) {
  const perfil = await meuPerfil();
  const { error } = await supabase.from("materiais_professor").insert({
    tenant_id: perfil.tenant_id,
    turma_id: turmaId,
    disciplina_id: disciplinaId,
    professor_id: perfil.id,
    tipo,
    titulo,
    descricao: descricao || null,
    url: url || null,
  });
  if (error) throw error;
}

export async function removerMaterial(materialId) {
  const { error } = await supabase.from("materiais_professor").delete().eq("id", materialId);
  if (error) throw error;
}

export async function avisosDaTurma(turmaId) {
  const { data, error } = await supabase
    .from("avisos_turma")
    .select("id, tipo, titulo, descricao, data_evento, created_at")
    .eq("turma_id", turmaId)
    .order("data_evento", { ascending: true, nullsFirst: false })
    .order("created_at", { ascending: false });
  if (error) throw error;
  return data ?? [];
}

export async function criarAvisoTurma({ turmaId, tipo, titulo, descricao, dataEvento }) {
  const perfil = await meuPerfil();
  const { error } = await supabase.from("avisos_turma").insert({
    tenant_id: perfil.tenant_id,
    turma_id: turmaId,
    professor_id: perfil.id,
    tipo,
    titulo,
    descricao: descricao || null,
    data_evento: dataEvento || null,
  });
  if (error) throw error;
}

export async function removerAvisoTurma(avisoId) {
  const { error } = await supabase.from("avisos_turma").delete().eq("id", avisoId);
  if (error) throw error;
}

// Materiais e avisos das turmas em que o aluno logado tem matricula ativa.
export async function materiaisEAvisosDoAluno() {
  const perfil = await meuPerfil();
  const { data: matriculas, error: eMat } = await supabase
    .from("matriculas")
    .select("turma_id")
    .eq("usuario_id", perfil.id)
    .eq("situacao", "ativa");
  if (eMat) throw eMat;

  const turmaIds = [...new Set((matriculas ?? []).map((m) => m.turma_id).filter(Boolean))];
  if (turmaIds.length === 0) return { materiais: [], avisos: [] };

  const [materiaisRes, avisosRes] = await Promise.all([
    supabase
      .from("materiais_professor")
      .select("id, tipo, titulo, descricao, url, turma_id, created_at, turma:turmas!materiais_prof_turma_tenant_fk_sc003(nome)")
      .in("turma_id", turmaIds)
      .order("created_at", { ascending: false }),
    supabase
      .from("avisos_turma")
      .select("id, tipo, titulo, descricao, data_evento, turma_id, created_at, turma:turmas!avisos_turma_turma_tenant_fk_sc003(nome)")
      .in("turma_id", turmaIds)
      .order("data_evento", { ascending: true, nullsFirst: false })
      .order("created_at", { ascending: false }),
  ]);
  if (materiaisRes.error) throw materiaisRes.error;
  if (avisosRes.error) throw avisosRes.error;

  return { materiais: materiaisRes.data ?? [], avisos: avisosRes.data ?? [] };
}

// Cria um usuario com perfil 'professor' (sem auth_user_id ainda) para que a
// pessoa ative o acesso com o convite emitido em seguida pelo RH.
export async function criarUsuarioProfessor({ nome, email }) {
  const perfil = await meuPerfil();
  const { data, error } = await supabase
    .from("usuarios")
    .insert({
      tenant_id: perfil.tenant_id,
      perfil: "professor",
      nome,
      email: email.trim().toLowerCase(),
    })
    .select()
    .single();
  if (error) throw error;
  return data;
}

// Dos usuários informados, quais ainda não ativaram o acesso (sem login vinculado).
export async function usuariosSemAcesso(usuarioIds) {
  const ids = [...new Set((usuarioIds ?? []).filter(Boolean))];
  if (!ids.length) return [];
  const { data, error } = await supabase.from("usuarios").select("id").in("id", ids).is("auth_user_id", null);
  if (error) throw error;
  return (data ?? []).map((u) => u.id);
}

// Usuario (qualquer perfil) ja existente com esse e-mail neste tenant. Existe
// para nunca duplicar login: "usuarios" tem unique constraint (tenant_id, email)
// e cadastros de teste anteriores (ou outro fluxo, ex.: aluno) podem ja ter
// criado uma linha com o mesmo e-mail antes do colaborador pedir acesso de professor.
async function buscarUsuarioPorEmailNoTenant(email, tenantId) {
  // Sem diferenciar maiúsculas: cadastros antigos podem ter gravado o e-mail como digitado.
  const alvo = email.trim().toLowerCase();
  const { data, error } = await supabase
    .from("usuarios")
    .select("id, perfil, nome, email")
    .eq("tenant_id", tenantId)
    .ilike("email", alvo.replace(/[\\%_]/g, "\\$&"));
  if (error) throw error;
  const iguais = (data ?? []).filter((u) => u.email?.trim().toLowerCase() === alvo);
  return iguais.find((u) => u.perfil !== "professor") ?? iguais[0] ?? null;
}

// Ponto único de entrada para dar acesso de professor a um colaborador do RH
// (colaboradores.usuario_id, migration 008). Reaproveita criarUsuarioProfessor
// usando nome/email já cadastrados no RH, sem pedir de novo, e evita criar um
// segundo login se o colaborador já tiver um usuario_id vinculado — ou se já
// existir um professor com esse e-mail no tenant. E-mail de outro perfil (aluno,
// responsável, gestão) é recusado: o RH nunca converte o perfil de ninguém.
export async function vincularAcessoProfessorColaborador(colaborador) {
  if (colaborador.usuario_id) return colaborador.usuario_id;
  if (!colaborador.email) {
    throw new Error("Cadastre um e-mail para este colaborador antes de dar acesso de professor.");
  }

  let usuarioId;
  let outroPerfil = false;
  try {
    const perfil = await meuPerfil();
    const existente = await buscarUsuarioPorEmailNoTenant(colaborador.email, perfil.tenant_id);
    if (existente) {
      outroPerfil = existente.perfil !== "professor";
      usuarioId = existente.id;
    } else {
      const usuario = await criarUsuarioProfessor({ nome: colaborador.nome, email: colaborador.email });
      usuarioId = usuario.id;
    }
  } catch (e) {
    console.error(e);
    throw new Error("Não foi possível criar o acesso de professor. Tente novamente.");
  }
  if (outroPerfil) {
    throw new Error("Este e-mail já é usado por outro perfil nesta escola. Informe outro e-mail para o professor.");
  }

  try {
    await atualizarColaborador(colaborador.id, { usuario_id: usuarioId });
  } catch (e) {
    console.error(e);
    throw new Error("Professor cadastrado, mas não foi possível vincular ao colaborador. Tente novamente.");
  }
  return usuarioId;
}

// Antes de reemitir o convite: se o e-mail foi corrigido no RH, corrige também o
// cadastro do professor que AINDA não ativou o acesso (o convite só vale para o
// e-mail do cadastro). Nunca mexe em login já ativo nem em outro perfil.
export async function corrigirEmailAntesDoConvite(colaborador) {
  const alvo = colaborador.email?.trim().toLowerCase();
  if (!alvo) return;
  const { data: atual, error } = await supabase.from("usuarios")
    .select("email, perfil, tenant_id, auth_user_id").eq("id", colaborador.usuario_id).single();
  if (error) throw error;
  if (atual.email === alvo || atual.auth_user_id || atual.perfil !== "professor") return;
  const dono = await buscarUsuarioPorEmailNoTenant(alvo, atual.tenant_id);
  if (dono && dono.id !== colaborador.usuario_id) {
    throw new Error("Este e-mail já é usado por outro cadastro nesta escola. Corrija o e-mail do colaborador.");
  }
  const { error: e2 } = await supabase.from("usuarios").update({ email: alvo })
    .eq("id", colaborador.usuario_id).eq("perfil", "professor").is("auth_user_id", null).select("id").single();
  if (e2) throw e2;
}

// KPIs do mes corrente (somas em centavos + contagens). RLS restringe ao tenant.
export async function kpisFinanceiro() {
  const agora = new Date();
  const ano = agora.getFullYear();
  const mes = agora.getMonth();
  const primeiroDiaMes = `${ano}-${String(mes + 1).padStart(2, "0")}-01`;
  const ultimoDiaMes = `${ano}-${String(mes + 1).padStart(2, "0")}-${String(new Date(ano, mes + 1, 0).getDate()).padStart(2, "0")}`;
  const hoje = agora.toISOString().slice(0, 10);

  const { data, error } = await supabase
    .from("titulos")
    .select("valor_centavos, data_vencimento, data_pagamento, situacao");
  if (error) throw error;
  const lista = data ?? [];

  const kpis = {
    aReceberMes: { total: 0, qtd: 0 },
    recebidoMes: { total: 0, qtd: 0 },
    vencidos: { total: 0, qtd: 0 },
  };
  for (const t of lista) {
    if (t.situacao === "aberto" && t.data_vencimento >= primeiroDiaMes && t.data_vencimento <= ultimoDiaMes) {
      kpis.aReceberMes.total += t.valor_centavos || 0;
      kpis.aReceberMes.qtd += 1;
    }
    if (t.situacao === "pago" && t.data_pagamento && t.data_pagamento >= primeiroDiaMes && t.data_pagamento <= ultimoDiaMes) {
      kpis.recebidoMes.total += t.valor_centavos || 0;
      kpis.recebidoMes.qtd += 1;
    }
    if (t.situacao === "aberto" && t.data_vencimento < hoje) {
      kpis.vencidos.total += t.valor_centavos || 0;
      kpis.vencidos.qtd += 1;
    }
  }
  return kpis;
}


/* ============================================================
   PHASE 8: CRM + AUTOMAÇÕES + WHATSAPP STUB
   ============================================================ */

async function contextoAutenticado() {
  const perfil = await meuPerfil();
  if (!perfil) throw new Error("É necessário estar autenticado.");
  return { perfil, tenantId: perfil.tenant_id, usuarioId: perfil.id };
}

function textoBuscaSeguro(valor) {
  return String(valor ?? "").replace(/[,%()]/g, " ").trim();
}

export async function criarContato({ nome, email, telefone, tipo = "lead", fonte, notas }) {
  const { tenantId, usuarioId } = await contextoAutenticado();
  const { data, error } = await supabase.from("contacts").insert({
    nome: String(nome || "").trim(), email: email || null, telefone: telefone || null,
    tipo, fonte: fonte || null, notas: notas || null, tenant_id: tenantId, criado_por: usuarioId,
  }).select().single();
  if (error) throw error;
  return data;
}

export async function listarContatos({ tipo, status, busca } = {}) {
  const { tenantId } = await contextoAutenticado();
  let query = supabase.from("contacts").select("*").eq("tenant_id", tenantId);
  if (tipo) query = query.eq("tipo", tipo);
  if (status) query = query.eq("status", status);
  const termo = textoBuscaSeguro(busca);
  if (termo) query = query.or(`nome.ilike.%${termo}%,email.ilike.%${termo}%,telefone.ilike.%${termo}%`);
  const { data, error } = await query.order("data_primeiro_contato", { ascending: false });
  if (error) throw error;
  return data ?? [];
}

export async function obterContato(contatoId) {
  const { tenantId } = await contextoAutenticado();
  const { data, error } = await supabase.from("contacts")
    .select("*, contact_messages(*)").eq("id", contatoId).eq("tenant_id", tenantId).single();
  if (error) throw error;
  return data;
}

export async function atualizarContato(contatoId, dados = {}) {
  const { tenantId } = await contextoAutenticado();
  const permitidos = ["nome", "email", "telefone", "tipo", "status", "fonte", "notas"];
  const patch = Object.fromEntries(permitidos.filter((campo) => dados[campo] !== undefined).map((campo) => [campo, dados[campo]]));
  const { data, error } = await supabase.from("contacts").update(patch).eq("id", contatoId).eq("tenant_id", tenantId).select().single();
  if (error) throw error;
  return data;
}

export async function deletarContato(contatoId) {
  return atualizarContato(contatoId, { status: "inativo" });
}

export async function atualizarUltimoContatoData(contatoId) {
  const { tenantId } = await contextoAutenticado();
  const { data, error } = await supabase.from("contacts").update({ data_ultimo_contato: new Date().toISOString() })
    .eq("id", contatoId).eq("tenant_id", tenantId).select().single();
  if (error) throw error;
  return data;
}

export async function criarAutomacao({ nome, descricao, tipo, triggerTipo, triggerDados = {}, acaoTipo, acaoDados = {} }) {
  const { tenantId, usuarioId } = await contextoAutenticado();
  const { data, error } = await supabase.from("automations").insert({
    nome, descricao: descricao || null, tipo, trigger_tipo: triggerTipo, trigger_dados: triggerDados,
    acao_tipo: acaoTipo, acao_dados: acaoDados, tenant_id: tenantId, criado_por: usuarioId,
  }).select().single();
  if (error) throw error;
  return data;
}

export async function listarAutomacoes() {
  const { tenantId } = await contextoAutenticado();
  const { data, error } = await supabase.from("automations").select("*").eq("tenant_id", tenantId).eq("ativo", true).order("criado_em", { ascending: false });
  if (error) throw error;
  return data ?? [];
}

export async function obterAutomacao(automacaoId) {
  const { tenantId } = await contextoAutenticado();
  const { data, error } = await supabase.from("automations").select("*").eq("id", automacaoId).eq("tenant_id", tenantId).single();
  if (error) throw error;
  return data;
}

export async function atualizarAutomacao(automacaoId, dados = {}) {
  const { tenantId } = await contextoAutenticado();
  const permitidos = ["nome", "descricao", "tipo", "trigger_tipo", "trigger_dados", "acao_tipo", "acao_dados", "ativo"];
  const patch = Object.fromEntries(permitidos.filter((campo) => dados[campo] !== undefined).map((campo) => [campo, dados[campo]]));
  const { data, error } = await supabase.from("automations").update(patch).eq("id", automacaoId).eq("tenant_id", tenantId).select().single();
  if (error) throw error;
  return data;
}

export async function desativarAutomacao(automacaoId) {
  return atualizarAutomacao(automacaoId, { ativo: false });
}

export async function criarTemplateWhatsapp({ nome, corpo, variaveis = {} }) {
  const { tenantId, usuarioId } = await contextoAutenticado();
  const { data, error } = await supabase.from("whatsapp_templates").insert({
    nome, corpo, variaveis, tenant_id: tenantId, criado_por: usuarioId,
  }).select().single();
  if (error) throw error;
  return data;
}

export async function listarTemplatesWhatsapp() {
  const { tenantId } = await contextoAutenticado();
  const { data, error } = await supabase.from("whatsapp_templates").select("*").eq("tenant_id", tenantId).order("criado_em", { ascending: false });
  if (error) throw error;
  return data ?? [];
}

export async function atualizarTemplateWhatsapp(templateId, { nome, corpo, variaveis } = {}) {
  const { tenantId } = await contextoAutenticado();
  const patch = {};
  if (nome !== undefined) patch.nome = nome;
  if (corpo !== undefined) patch.corpo = corpo;
  if (variaveis !== undefined) patch.variaveis = variaveis;
  const { data, error } = await supabase.from("whatsapp_templates").update(patch).eq("id", templateId).eq("tenant_id", tenantId).select().single();
  if (error) throw error;
  return data;
}

export async function deletarTemplateWhatsapp(templateId) {
  const { tenantId } = await contextoAutenticado();
  const { error } = await supabase.from("whatsapp_templates").delete().eq("id", templateId).eq("tenant_id", tenantId);
  if (error) throw error;
}

export async function enviarMensagemContato(contatoId, templateId, variaveis = {}) {
  const contato = await obterContato(contatoId);
  if (!contato.telefone) throw new Error("Contato sem telefone");
  const templates = await listarTemplatesWhatsapp();
  const template = templates.find((item) => item.id === templateId);
  if (!template) throw new Error("Template WhatsApp não encontrado");
  let mensagem = template.corpo;
  for (const [chave, valor] of Object.entries(variaveis)) mensagem = mensagem.replaceAll(`{{${chave}}}`, String(valor));
  const { data, error } = await supabase.from("contact_messages").insert({
    contact_id: contatoId, automation_id: null, canal: "whatsapp", destinatario: contato.telefone,
    corpo: mensagem, variaveis_usadas: { ...variaveis, _template_id: templateId }, status: "enviado", tentativas: 1,
  }).select().single();
  if (error) throw error;
  await atualizarUltimoContatoData(contatoId);
  console.info(`[WhatsApp STUB] Para: ${contato.telefone}\nMensagem:\n${mensagem}`);
  return data;
}

export async function listarMensagensContato(contatoId) {
  await obterContato(contatoId);
  const { data, error } = await supabase.from("contact_messages").select("*").eq("contact_id", contatoId).order("criado_em", { ascending: false });
  if (error) throw error;
  return data ?? [];
}

export async function listarMensagensAutomacao(automacaoId) {
  await contextoAutenticado();
  const { data, error } = await supabase.from("contact_messages")
    .select("*").eq("automation_id", automacaoId).order("criado_em", { ascending: false });
  if (error) throw error;
  // A policy messages_select_staff já restringe o histórico ao tenant atual.
  return data ?? [];
}

// Alias com a grafia usada no documento inicial do sprint.
export const listarMensagensAutomazeao = listarMensagensAutomacao;

export async function executarAutomacoesPorTrigger(triggerTipo) {
  const automacoes = (await listarAutomacoes()).filter((automacao) => automacao.trigger_tipo === triggerTipo);
  console.info(`[Automações] ${automacoes.length} automação(ões) encontradas para ${triggerTipo}.`);
  return automacoes;
}

// Alias com a grafia usada no documento inicial do sprint.
export const executarAutomacaosPorTrigger = executarAutomacoesPorTrigger;

/* ============================================================
   PHASE 9: PULSO (CHECK-IN + COMUNIDADE)
   ============================================================ */

export async function criarCheckIn({ humor, energia, estresse, notas }) {
  const { tenantId, usuarioId } = await contextoAutenticado();
  const { data, error } = await supabase.from("check_ins").insert({ usuario_id: usuarioId, tenant_id: tenantId, humor, energia, estresse, notas: notas || null }).select().single();
  if (error) throw error;
  return data;
}

export async function meuCheckInHoje() {
  const { usuarioId } = await contextoAutenticado();
  const inicio = new Date(); inicio.setHours(0, 0, 0, 0);
  const fim = new Date(inicio); fim.setDate(fim.getDate() + 1);
  const { data, error } = await supabase.from("check_ins").select("*").eq("usuario_id", usuarioId)
    .gte("criado_em", inicio.toISOString()).lt("criado_em", fim.toISOString()).order("criado_em", { ascending: false }).limit(1).maybeSingle();
  if (error) throw error;
  return data;
}

export async function listarCheckIns(dias = 7) {
  const { usuarioId } = await contextoAutenticado();
  const limite = new Date(); limite.setDate(limite.getDate() - Number(dias || 7));
  const { data, error } = await supabase.from("check_ins").select("*").eq("usuario_id", usuarioId).gte("criado_em", limite.toISOString()).order("criado_em", { ascending: false });
  if (error) throw error;
  return data ?? [];
}

export async function criarPostComunidade({ titulo, conteudo, tipo }) {
  const { tenantId, usuarioId } = await contextoAutenticado();
  const { data, error } = await supabase.from("community_posts").insert({ usuario_id: usuarioId, tenant_id: tenantId, titulo: titulo || null, conteudo, tipo: tipo || null }).select("*, usuarios(nome, avatar_url)").single();
  if (error) throw error;
  return data;
}

export async function listarPostsComunidade({ tipo, pagina = 1, limite = 20 } = {}) {
  const { tenantId } = await contextoAutenticado();
  const inicio = Math.max(0, (Number(pagina) - 1) * Number(limite));
  const tamanho = Math.min(100, Math.max(1, Number(limite)));
  let query = supabase.from("community_posts").select("*, usuarios(nome, avatar_url), community_comments(count), community_likes(count)", { count: "exact" }).eq("tenant_id", tenantId);
  if (tipo) query = query.eq("tipo", tipo);
  const { data, error, count } = await query.order("criado_em", { ascending: false }).range(inicio, inicio + tamanho - 1);
  if (error) throw error;
  return { posts: data ?? [], total: count ?? 0, pagina: Number(pagina), limite: tamanho };
}

export async function obterPostComunidade(postId) {
  const { tenantId } = await contextoAutenticado();
  const { data, error } = await supabase.from("community_posts").select("*, usuarios(nome, avatar_url), community_comments(*, usuarios(nome, avatar_url))").eq("id", postId).eq("tenant_id", tenantId).single();
  if (error) throw error;
  return data;
}

export async function atualizarPostComunidade(postId, { titulo, conteudo, tipo } = {}) {
  const { usuarioId, tenantId } = await contextoAutenticado();
  const { data, error } = await supabase.from("community_posts").update({ titulo, conteudo, tipo }).eq("id", postId).eq("usuario_id", usuarioId).eq("tenant_id", tenantId).select().single();
  if (error) throw error;
  return data;
}

export async function deletarPostComunidade(postId) {
  const { usuarioId, tenantId } = await contextoAutenticado();
  const { error } = await supabase.from("community_posts").delete().eq("id", postId).eq("usuario_id", usuarioId).eq("tenant_id", tenantId);
  if (error) throw error;
}

export async function criarComentario(postId, conteudo) {
  const { usuarioId } = await contextoAutenticado();
  const { data, error } = await supabase.from("community_comments").insert({ post_id: postId, usuario_id: usuarioId, conteudo }).select("*, usuarios(nome, avatar_url)").single();
  if (error) throw error;
  return data;
}

export async function listarComentarios(postId) {
  const { data, error } = await supabase.from("community_comments").select("*, usuarios(nome, avatar_url)").eq("post_id", postId).order("criado_em", { ascending: true });
  if (error) throw error;
  return data ?? [];
}

export async function deletarComentario(comentarioId) {
  const { usuarioId } = await contextoAutenticado();
  const { error } = await supabase.from("community_comments").delete().eq("id", comentarioId).eq("usuario_id", usuarioId);
  if (error) throw error;
}

export async function darLike(postId) {
  const { usuarioId } = await contextoAutenticado();
  const { error } = await supabase.from("community_likes").insert({ post_id: postId, usuario_id: usuarioId });
  if (error && error.code !== "23505") throw error;
}

export async function removerLike(postId) {
  const { usuarioId } = await contextoAutenticado();
  const { error } = await supabase.from("community_likes").delete().eq("post_id", postId).eq("usuario_id", usuarioId);
  if (error) throw error;
}

export async function eu_dei_like(postId) {
  const { usuarioId } = await contextoAutenticado();
  const { data, error } = await supabase.from("community_likes").select("id").eq("post_id", postId).eq("usuario_id", usuarioId).maybeSingle();
  if (error) throw error;
  return Boolean(data);
}

/* ============================================================
   PHASE 10: B2G API PUBLICA
   ============================================================ */

export async function validarApiKey(chave) {
  const { data, error } = await supabase.from("api_keys").select("tenant_id").eq("chave", chave).eq("ativo", true)
    .or(`expires_at.is.null,expires_at.gt.${new Date().toISOString()}`).single();
  if (error || !data) throw new Error("API key inválida ou expirada");
  return data.tenant_id;
}

export async function listarContatosPorApiKey(chave) {
  const tenantId = await validarApiKey(chave);
  const { data, error } = await supabase.from("contacts").select("id, nome, email, telefone, tipo, status, criado_em").eq("tenant_id", tenantId).eq("status", "ativo");
  if (error) throw error;
  return data ?? [];
}

export async function criarContatoViaApi(chave, { nome, email, telefone, tipo = "lead", fonte } = {}) {
  const tenantId = await validarApiKey(chave);
  const { data, error } = await supabase.from("contacts").insert({ nome, email, telefone, tipo, fonte, tenant_id: tenantId }).select().single();
  if (error) throw error;
  return data;
}

export async function gerarApiKey(nome, descricao) {
  const { tenantId } = await contextoAutenticado();
  const chave = Array.from(globalThis.crypto.getRandomValues(new Uint8Array(32))).map((byte) => byte.toString(16).padStart(2, "0")).join("");
  const { data, error } = await supabase.from("api_keys").insert({ tenant_id: tenantId, chave, nome, descricao: descricao || null }).select("id, nome, descricao, chave, ativo, criado_em, expires_at").single();
  if (error) throw error;
  return data;
}

export async function listarApiKeys() {
  const { tenantId } = await contextoAutenticado();
  const { data, error } = await supabase.from("api_keys").select("id, nome, descricao, ativo, criado_em, ultimo_uso, expires_at").eq("tenant_id", tenantId).order("criado_em", { ascending: false });
  if (error) throw error;
  return data ?? [];
}

export async function desativarApiKey(keyId) {
  const { tenantId } = await contextoAutenticado();
  const { data, error } = await supabase.from("api_keys").update({ ativo: false }).eq("id", keyId).eq("tenant_id", tenantId).select().single();
  if (error) throw error;
  return data;
}
