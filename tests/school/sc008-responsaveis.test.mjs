// PKG-1 — regras puras da tela de responsáveis (src/lib/vinculos.js) e o
// resumo do portal (src/lib/apiResponsaveis.js). A autorização real é testada no
// PostgreSQL descartável (tests/school/sql/sc008_responsaveis_qa.sql).
import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import {
  PARENTESCOS, parentescoInfo, rotuloParentesco, validarResponsavel, validarVinculo,
  validarRevogacao, formatarData, mascararConvite, linkConvite, mensagemErroVinculo,
  rotaDoHash, capturarConviteDaUrl, convitePendente, limparConvitePendente,
  erroSeguro, mensagemPrimeiroAcesso, CHAVE_CONVITE_PENDENTE,
} from "../../src/lib/vinculos.js";
import { resumoPorAluno } from "../../src/lib/resumoPortal.js";
import { ativarConvite } from "../../src/lib/ativarConvite.js";

const migration = fs.readFileSync(new URL("../../supabase/migrations/054_kora_school_sc008_guardians.sql", import.meta.url), "utf8");
const api = fs.readFileSync(new URL("../../src/lib/apiResponsaveis.js", import.meta.url), "utf8");
const app = fs.readFileSync(new URL("../../src/App.jsx", import.meta.url), "utf8");

test("parentescos espelham o CHECK da 054 (lista fechada)", () => {
  const ids = PARENTESCOS.map((p) => p.id);
  assert.deepEqual(ids, ["pai", "mae", "avo", "avoa", "tio", "tia", "irmao", "irma", "padrasto", "madrasta", "tutor", "outro"]);
  const lista = ids.map((i) => `'${i}'`).join(", ");
  assert.ok(migration.includes(`CHECK (parentesco IN (${lista}))`), "CHECK da tabela");
  assert.equal(migration.split(`v_parentesco NOT IN (${lista})`).length, 3, "validação em criar/atualizar");
  assert.equal(rotuloParentesco("avoa"), "Avó");
  assert.equal(rotuloParentesco("tutor"), "Tutor(a)");
  assert.equal(parentescoInfo("babá"), null);
});

test("pré-validação do responsável orienta, mas não substitui o banco", () => {
  assert.equal(validarResponsavel({ nome: "Maria da Silva", email: "maria@escola.invalid" }), null);
  assert.match(validarResponsavel({ nome: " ", email: "maria@escola.invalid" }), /nome/);
  assert.match(validarResponsavel({ nome: "x".repeat(121), email: "a@b.invalid" }), /120/);
  assert.match(validarResponsavel({ nome: "Maria", email: "sem-arroba" }), /e-mail/);
  assert.match(validarResponsavel({ nome: "Maria", email: "a@b.invalid", cpf: "123" }), /CPF/);
  assert.equal(validarResponsavel({ nome: "Maria", email: "a@b.invalid", cpf: "123.456.789-01" }), null);
  assert.match(validarResponsavel({ nome: "Maria", email: "a@b.invalid", telefone: "123" }), /telefone/);
});

test("vínculo: responsável e aluno distintos, parentesco da lista", () => {
  assert.equal(validarVinculo({ responsavelId: "r", alunoId: "a", parentesco: "mae" }), null);
  assert.match(validarVinculo({ responsavelId: "", alunoId: "a", parentesco: "mae" }), /responsável/);
  assert.match(validarVinculo({ responsavelId: "r", alunoId: "", parentesco: "mae" }), /aluno/);
  assert.match(validarVinculo({ responsavelId: "x", alunoId: "x", parentesco: "mae" }), /diferentes/);
  assert.match(validarVinculo({ responsavelId: "r", alunoId: "a", parentesco: "primo" }), /parentesco/);
});

test("revogação exige motivo entre 3 e 500 caracteres", () => {
  assert.match(validarRevogacao("  a "), /motivo/);
  assert.match(validarRevogacao("x".repeat(501)), /500/);
  assert.equal(validarRevogacao("  Mudança   de escola "), null);
});

test("convite: link de primeiro acesso e máscara nunca expõem o token inteiro", () => {
  const token = "a".repeat(60) + "bcd";
  assert.equal(mascararConvite(token), "aaaa…abcd");
  assert.equal(mascararConvite(""), "");
  assert.equal(linkConvite(""), "");
});

test("datas do histórico sem fuso", () => {
  assert.equal(formatarData("2027-03-01"), "01/03/2027");
  assert.equal(formatarData("2027-03-01T12:00:00Z"), "01/03/2027");
  assert.equal(formatarData(null), "");
});

test("toda mensagem mapeada existe literalmente na migration 054 ou no convite da 039", () => {
  const m039 = fs.readFileSync(new URL("../../supabase/migrations/039_kora_school_session_authority.sql", import.meta.url), "utf8");
  const src = fs.readFileSync(new URL("../../src/lib/vinculos.js", import.meta.url), "utf8");
  const chaves = [...src.matchAll(/^ {2}"([^"]+)": "/gm)].map((m) => m[1]);
  assert.ok(chaves.length >= 20, `chaves mapeadas: ${chaves.length}`);
  for (const chave of chaves) {
    assert.ok(migration.includes(`'${chave}'`) || m039.includes(`'${chave}'`), `mensagem ausente: ${chave}`);
  }
});

test("erros: mensagem exata vira texto; desconhecido cai no genérico pelo código", () => {
  assert.equal(mensagemErroVinculo({ code: "42501", message: "gestao ativa da escola requerida" }),
    "Sem permissão: só a gestão da escola pode cadastrar responsáveis e gerenciar vínculos.");
  assert.equal(mensagemErroVinculo({ code: "23514", message: "vinculo revogado e imutavel" }),
    "Vínculo revogado: fica só para consulta. Para reativar, crie um novo vínculo.");
  assert.equal(mensagemErroVinculo({ code: "42501", message: "permission denied for function revogar_vinculo_responsavel" }),
    "Sem permissão para esta operação.");
  assert.equal(mensagemErroVinculo({ code: "XX000", message: "?" }), "Não foi possível concluir a operação. Tente novamente.");
  assert.match(mensagemErroVinculo(new TypeError("Failed to fetch")), /conexão/);
});

test("camada de dados só usa RPCs oficiais e nunca envia tenant", () => {
  for (const rpc of ["criar_responsavel", "criar_vinculo_responsavel", "atualizar_vinculo_responsavel", "revogar_vinculo_responsavel", "criar_convite_vinculo"]) {
    assert.ok(api.includes(`supabase.rpc("${rpc}"`), rpc);
    assert.ok(migration.includes(`CREATE OR REPLACE FUNCTION public.${rpc}(`) || fs.readFileSync(new URL("../../supabase/migrations/039_kora_school_session_authority.sql", import.meta.url), "utf8").includes(`function public.${rpc}(`), `${rpc} existe`);
  }
  assert.ok(!/p_tenant|tenant_id:/.test(api), "o cliente nunca envia tenant_id");
  assert.ok(!/\.delete\(|\.update\(/.test(api), "o cliente não apaga nem atualiza vínculos direto (só RPC)");
});

test("RPCs de escrita da 054 são SECURITY INVOKER, exigem gestão e não apagam", () => {
  for (const nome of ["criar_responsavel", "criar_vinculo_responsavel", "atualizar_vinculo_responsavel", "revogar_vinculo_responsavel"]) {
    const i = migration.indexOf(`CREATE OR REPLACE FUNCTION public.${nome}(`);
    const corpo = migration.slice(i, migration.indexOf("$$;", i));
    assert.ok(/SECURITY INVOKER/.test(corpo) && !/SECURITY DEFINER/.test(corpo), nome);
    assert.ok(corpo.includes("gestao ativa da escola requerida"), nome);
    assert.ok(!/\bDELETE\b/i.test(corpo), `${nome} não apaga`);
  }
  assert.ok(migration.includes("GRANT UPDATE (parentesco, principal, autorizado_retirar, ativo, revogado_motivo)"));
  assert.ok(!/GRANT[^;]*DELETE/i.test(migration.replace(/--[^\n]*/g, "")), "nenhum DELETE concedido");
  assert.ok(!migration.includes("CREATE POLICY vinculos_professor"), "nenhuma policy para professor");
});

test("portal do responsável resolvido pela sessão, não por parâmetro", () => {
  for (const nome of ["responsavel_vinculado", "responsavel_na_turma"]) {
    const i = migration.indexOf(`CREATE OR REPLACE FUNCTION public.${nome}(`);
    const corpo = migration.slice(i, migration.indexOf("$$;", i));
    assert.ok(/SECURITY DEFINER/.test(corpo), nome);
    assert.ok(corpo.includes("v.responsavel_id = public.current_usuario_id()"), nome);
    assert.ok(corpo.includes("v.tenant_id = public.current_tenant_id()"), nome);
    assert.ok(corpo.includes("v.ativo IS TRUE"), nome);
  }
});

test("App roteia o perfil responsavel para o portal próprio", () => {
  assert.ok(app.includes('perfil.perfil === "responsavel"') && app.includes("<ResponsavelApp"));
  assert.ok(app.includes('setActiveTab("responsaveis")') && app.includes("<GestaoResponsaveis"));
});

test("resumo do portal: frequência geral e notas por aluno, sem misturar alunos", () => {
  const alunos = [
    { aluno_id: "a1", parentesco: "mae", autorizado_retirar: true, alunos: { nome: "Ana" } },
    { aluno_id: "a2", parentesco: "pai", autorizado_retirar: false, alunos: { nome: "Bruno" } },
  ];
  const freq = [
    { usuario_id: "a1", turma_id: "t", disciplina_id: "d1", total_presencas: 8, total_ausencias: 2, total_justificadas: 2, total_aulas: 10, percentual_frequencia: "80.0" },
    { usuario_id: "a2", turma_id: "t", disciplina_id: "d1", total_presencas: 5, total_ausencias: 5, total_justificadas: 0, total_aulas: 10, percentual_frequencia: "50.0" },
  ];
  const tent = [
    { id: "t1", usuario_id: "a1", avaliacao_id: "x", numero_tentativa: 1, nota: "8.50", nota_maxima: "10.00", percentual: "85" },
    { id: "t2", usuario_id: "a1", avaliacao_id: "x", numero_tentativa: 0, nota: null },
    { id: "t3", usuario_id: "a2", avaliacao_id: "x", numero_tentativa: 1, nota: "6", nota_maxima: "10", percentual: "60" },
  ];
  const nomes = { turmas: { t: "7A" }, disciplinas: { d1: "Matemática" } };
  const r = resumoPorAluno(alunos, freq, tent, nomes);
  assert.equal(r.length, 2);
  assert.equal(r[0].nome, "Ana");
  assert.equal(r[0].frequenciaGeral, 100); // 8 presentes + 2 justificadas / 10
  assert.equal(r[1].frequenciaGeral, 50);
  assert.deepEqual(r[0].notas.map((n) => n.nota), [8.5]);
  assert.deepEqual(r[1].notas.map((n) => n.nota), [6]);
  assert.equal(r[0].frequencia[0].disciplina, "Matemática");
  assert.equal(r[0].autorizadoRetirar, true);
  assert.equal(resumoPorAluno([], [], [])[0], undefined);
  assert.equal(resumoPorAluno([{ aluno_id: "z", alunos: { nome: "Z" } }], [], [])[0].frequenciaGeral, null);
});

// ---------------------------------------------------------------------------
// Reaudit P2 — convite em fragmento (token NÃO vazio), captura, limpeza e
// reutilização; logs/erros sanitizados.
// ---------------------------------------------------------------------------
function memStorage() {
  const m = new Map();
  return { getItem: (k) => (m.has(k) ? m.get(k) : null), setItem: (k, v) => m.set(k, String(v)), removeItem: (k) => m.delete(k), _m: m };
}
const TOKEN = "0123456789abcdef".repeat(4); // 64 hex, sintético

test("linkConvite: token não vazio vai no FRAGMENTO, nunca na query string", () => {
  globalThis.window = { location: { origin: "https://escola.invalid", pathname: "/Kora-Learn/" } };
  const link = linkConvite(TOKEN);
  delete globalThis.window;
  assert.equal(link, `https://escola.invalid/Kora-Learn/#/primeiro-acesso?convite=${TOKEN}`);
  const url = new URL(link);
  assert.equal(url.search, "", "query string vazia: nada do convite vai para o servidor");
  assert.ok(!url.pathname.includes(TOKEN));
  assert.equal(rotaDoHash(url.hash), "#/primeiro-acesso");
});

test("captura: guarda o token, apaga o segredo da barra de endereço na hora", () => {
  const storage = memStorage();
  const calls = [];
  const loc = { hash: `#/primeiro-acesso?convite=${TOKEN}`, pathname: "/Kora-Learn/", search: "?utm=x" };
  const hist = { state: { k: 1 }, replaceState: (st, t, u) => calls.push([st, t, u]) };
  assert.equal(capturarConviteDaUrl(loc, hist, storage), true);
  assert.deepEqual(calls, [[{ k: 1 }, "", "/Kora-Learn/?utm=x#/primeiro-acesso"]]);
  assert.equal(convitePendente(storage), TOKEN);
  limparConvitePendente(storage);
  assert.equal(convitePendente(storage), null);
});

test("captura: token com formato inválido não é guardado (mas sai da URL)", () => {
  const storage = memStorage();
  let url = null;
  const loc = { hash: "#/primeiro-acesso?convite=curto", pathname: "/", search: "" };
  capturarConviteDaUrl(loc, { state: null, replaceState: (s, t, u) => { url = u; } }, storage);
  assert.equal(url, "/#/primeiro-acesso");
  assert.equal(storage._m.has(CHAVE_CONVITE_PENDENTE), false);
});

test("captura: sem convite no fragmento não mexe em nada", () => {
  const storage = memStorage();
  let called = false;
  assert.equal(capturarConviteDaUrl({ hash: "#/aluno", pathname: "/", search: "" }, { replaceState: () => { called = true; } }, storage), false);
  assert.equal(called, false);
  assert.equal(convitePendente(storage), null);
});

test("captura: token maiúsculo é normalizado; valor adulterado no storage é ignorado", () => {
  const storage = memStorage();
  capturarConviteDaUrl({ hash: `#/primeiro-acesso?convite=${TOKEN.toUpperCase()}`, pathname: "/", search: "" }, { state: null, replaceState: () => {} }, storage);
  assert.equal(convitePendente(storage), TOKEN);
  storage.setItem(CHAVE_CONVITE_PENDENTE, "x".repeat(64));
  assert.equal(convitePendente(storage), null);
});

test("erroSeguro: nunca devolve objeto cru, detalhe, hint, URL ou token", () => {
  const token = TOKEN;
  const bruto = {
    code: "42501", message: "permission denied for function criar_responsavel", details: `row ${token}`,
    hint: "https://x.invalid/?convite=" + token, name: "PostgrestError",
  };
  const seguro = erroSeguro(bruto);
  assert.deepEqual(Object.keys(seguro).sort(), ["code", "message"]);
  assert.equal(seguro.message, "permission denied for function");
  const serial = JSON.stringify(seguro);
  assert.ok(!serial.includes(token) && !serial.includes("x.invalid"));
  assert.deepEqual(erroSeguro({ code: "23514", message: "motivo da revogacao invalido" }), { code: "23514", message: "motivo da revogacao invalido" });
  assert.deepEqual(erroSeguro({ code: "XX999", message: "detalhe interno qualquer" }), { code: "XX999", message: "erro desconhecido" });
  assert.deepEqual(erroSeguro(new TypeError("Failed to fetch ?convite=" + token)), { code: null, message: "falha de conexao" });
  assert.deepEqual(erroSeguro(null), { code: null, message: "falha de conexao" });
  assert.deepEqual(erroSeguro({ code: "XX999", message: 'new row violates row-level security policy for table "x"' }), { code: "XX999", message: "row-level security" });
});

test("mensagemPrimeiroAcesso: só lista fechada; qualquer outra vira texto genérico", () => {
  assert.match(mensagemPrimeiroAcesso("convite invalido"), /inválido ou expirou/);
  assert.match(mensagemPrimeiroAcesso("cadastro ausente ou ambiguo"), /e-mail do cadastro/);
  assert.match(mensagemPrimeiroAcesso("identidade nao elegivel"), /já ativou/);
  const eco = mensagemPrimeiroAcesso("boom ?convite=" + TOKEN);
  assert.match(eco, /peça um novo convite/);
  assert.ok(!eco.includes(TOKEN));
});

// ---------------------------------------------------------------------------
// RH — primeiro acesso do professor por convite, com cadastro público desligado.
// ---------------------------------------------------------------------------
const lerFonte = (p) => fs.readFileSync(new URL(`../../${p}`, import.meta.url), "utf8");
function cenario({ convite = {}, usuario = {}, identidade = "preparada", enviado = true } = {}) {
  const chamadas = [];
  return {
    chamadas,
    deps: {
      agora: () => 1000,
      hash: async (t) => `h:${t}`,
      buscarConvite: async (h) => (h === `h:${TOKEN}` && convite ? { usuario_id: "u1", tenant_id: "A", expires_at: new Date(2000).toISOString(), consumed_at: null, ...convite } : null),
      buscarUsuario: async () => (usuario ? { tenant_id: "A", email: "Prof@escola.invalid", perfil: "professor", ativo: true, auth_user_id: null, ...usuario } : null),
      prepararIdentidade: async (...args) => { chamadas.push(["preparar", ...args]); return identidade; },
      enviarConvite: async (...args) => { chamadas.push(["enviar", ...args]); return enviado; },
    },
  };
}
const pedido = { email: " prof@ESCOLA.invalid ", senha: "senha-sintetica", convite: TOKEN };

test("ativar-convite: ignora senha de quem pede, protege a identidade e só depois envia o e-mail", async () => {
  const c = cenario();
  assert.deepEqual(await ativarConvite(pedido, c.deps), { status: 200, corpo: { estado: "confirmacao_enviada" } });
  assert.deepEqual(c.chamadas, [["preparar", "prof@escola.invalid"], ["enviar", "prof@escola.invalid"]]);
  assert.equal((await ativarConvite(pedido, cenario({ enviado: false }).deps)).corpo.estado, "confirmacao_pendente");
  const confirmada = cenario({ identidade: "confirmada" });
  assert.equal((await ativarConvite(pedido, confirmada.deps)).corpo.estado, "conta_existente");
  assert.deepEqual(confirmada.chamadas, [["preparar", "prof@escola.invalid"]], "conta confirmada: nenhum envio");
  const falha = cenario();
  falha.deps.prepararIdentidade = async () => { throw new Error("proteger_identidade"); };
  await assert.rejects(ativarConvite(pedido, falha.deps));
  assert.deepEqual(falha.chamadas, [], "sem proteger a identidade, nada é enviado");
});

test("ativar-convite: qualquer recusa acontece ANTES de criar identidade", async () => {
  const casos = [
    [{ ...pedido, convite: undefined }, {}, "convite invalido"],
    [{ ...pedido, convite: "f".repeat(64) }, {}, "convite invalido"],
    [pedido, { convite: { expires_at: new Date(1000).toISOString() } }, "convite invalido"],
    [pedido, { convite: { expires_at: "data ruim" } }, "convite invalido"],
    [pedido, { convite: { consumed_at: new Date(1).toISOString() } }, "convite invalido"],
    [pedido, { usuario: null }, "convite invalido"],
    [pedido, { usuario: { tenant_id: "B" } }, "convite invalido"],
    [pedido, { usuario: { ativo: false } }, "convite invalido"],
    [pedido, { usuario: { auth_user_id: "x" } }, "convite invalido"],
    [pedido, { usuario: { perfil: "super_admin" } }, "convite invalido"],
    [{ ...pedido, email: "outro@escola.invalid" }, {}, "cadastro ausente ou ambiguo"],
    [null, {}, "convite invalido"],
  ];
  for (const [entrada, opcoes, erro] of casos) {
    const c = cenario(opcoes);
    const r = await ativarConvite(entrada, c.deps);
    assert.ok(r.status >= 400, erro);
    assert.deepEqual(r.corpo, { erro });
    assert.deepEqual(c.chamadas, [], `${erro}: nada criado nem enviado`);
  }
});

test("Edge Function: identidade nasce sem confirmação e nenhuma tabela é escrita", () => {
  const fn = lerFonte("supabase/functions/ativar-convite/index.ts");
  assert.ok(!fn.includes("email_confirm") && !fn.includes("createUser") && fn.includes("inviteUserByEmail(email)"));
  assert.ok(fn.includes("password: senhaDescartavel()") && !/entrada\??\.senha/.test(fn + lerFonte("src/lib/ativarConvite.js")));
  assert.ok(!/\.(insert|update|upsert|delete|rpc)\(/.test(fn));
  assert.ok(!/service_?role/i.test(["api.js", "ativarConvite.js", "vinculos.js"].map((f) => lerFonte(`src/lib/${f}`)).join("")));
});

test("primeiro acesso não usa cadastro público e o RH não converte perfis", () => {
  const fonteApi = lerFonte("src/lib/api.js");
  const trecho = (nome) => { const i = fonteApi.indexOf(`function ${nome}(`); return fonteApi.slice(i, fonteApi.indexOf("\n}\n", i)); };
  assert.ok(trecho("primeiroAcesso").includes('functions.invoke("ativar-convite"') && !trecho("primeiroAcesso").includes("signUp"));
  assert.ok(!trecho("vincularAcessoProfessorColaborador").includes(".update("));
  const rh = lerFonte("src/RH.jsx");
  assert.ok(rh.includes("reemitirConvite(colab.usuario_id)") && rh.includes("aguardando ativação"));
  assert.ok(!rh.includes("Login de professor criado"));
});
