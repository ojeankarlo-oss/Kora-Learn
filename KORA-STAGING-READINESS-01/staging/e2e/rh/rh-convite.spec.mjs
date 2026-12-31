// Jornada do RH no app real: professor sintético, cadastro público OFF, confirmação ON.
import { test, expect } from "@playwright/test";
import { readFileSync } from "node:fs";
import { execFileSync } from "node:child_process";
import { createClient } from "@supabase/supabase-js";

const M = JSON.parse(readFileSync(new URL("../../fixtures/fixture-manifest.json", import.meta.url), "utf8"));
const { KORA_STG_FIXTURE_PASSWORD: PASSWORD, KORA_STG_API_URL: API, KORA_STG_ANON_KEY: ANON, KORA_STG_DB_URL: DB } = process.env;
const MAIL = "http://127.0.0.1:54324/api/v1";
const RUN = Date.now();
const prof = (n) => ({ nome: `RH Professor ${n}`, email: `rh-prof-${n}-${RUN}@kora-staging.invalid`.toLowerCase() });
const P1 = prof("Um"), P2 = prof("Dois"), P3 = prof("Tres"), P4 = prof("Quatro");
const SENHA = `Rh-${RUN}-aA1!`;
const st = {};

test.describe.configure({ mode: "serial" });
test.setTimeout(120_000);

const sql = (q) => execFileSync("psql", [DB, "-v", "ON_ERROR_STOP=1", "-At", "-c", q], { encoding: "utf8" }).trim();
const cliente = () => createClient(API, ANON, { auth: { persistSession: false, autoRefreshToken: false } });
async function como(email, senha = PASSWORD) {
  const c = cliente();
  const { error } = await c.auth.signInWithPassword({ email, password: senha });
  expect(error, `login ${email}`).toBeNull();
  return c;
}
async function ativar(corpo) {
  const r = await fetch(`${API}/functions/v1/ativar-convite`, { method: "POST", headers: { "Content-Type": "application/json", apikey: ANON }, body: JSON.stringify(corpo) });
  return { status: r.status, corpo: await r.json() };
}
async function configuracaoPiloto() {
  const s = await (await fetch(`${API}/auth/v1/settings`, { headers: { apikey: ANON } })).json();
  expect(s.disable_signup, "cadastro público OFF").toBe(true);
  expect(s.mailer_autoconfirm, "confirmação de e-mail ON").toBe(false);
  const { data, error } = await cliente().auth.signUp({ email: `publico-${Date.now()}@kora-staging.invalid`, password: SENHA });
  expect(error?.code).toBe("signup_disabled");
  expect(data.session).toBeNull();
}
async function linkDeConfirmacao(email) {
  for (let i = 0; i < 20; i += 1) {
    const { messages = [] } = await (await fetch(`${MAIL}/search?query=${encodeURIComponent(`to:"${email}"`)}`)).json();
    if (messages.length) {
      const m = await (await fetch(`${MAIL}/message/${messages[0].ID}`)).json();
      const link = m.HTML.match(/href="([^"]*\/auth\/v1\/verify[^"]*)"/)?.[1];
      if (link) return link.replaceAll("&amp;", "&");
    }
    await new Promise((r) => setTimeout(r, 1000));
  }
  throw new Error("e-mail de confirmação não chegou");
}
async function preencherLogin(page, email, senha) {
  await page.getByPlaceholder("voce@exemplo.com").first().fill(email);
  await page.getByPlaceholder("••••••••").fill(senha);
  await page.getByRole("button", { name: "Entrar", exact: true }).click();
}
async function abrirRH(page) {
  await page.goto("./");
  await preencherLogin(page, M.users.gestorA.email, PASSWORD);
  await page.getByRole("button", { name: "RH", exact: true }).click();
  await expect(page.getByText("Colaboradores", { exact: true })).toBeVisible();
}
async function cadastrar(page, { nome, email }) {
  await page.getByRole("button", { name: "Cadastrar colaborador" }).first().click();
  await page.getByPlaceholder("Nome completo").fill(nome);
  await page.getByPlaceholder("colaborador@exemplo.com").fill(email);
  await page.getByPlaceholder("Ex.: Professora").fill("Professor");
  await page.locator("form").getByRole("button", { name: "Cadastrar colaborador" }).click();
  await expect(linha(page, nome)).toBeVisible();
}
const linha = (page, nome) => page.locator("div").filter({ hasText: nome }).filter({ has: page.getByRole("button", { name: "Editar" }) }).last();
const codigo = (page) => page.getByRole("status").locator("code");
const token = (link) => link.split("convite=")[1];
async function pedirEmail(page, link, email) {
  await page.goto(link);
  await expect(page).not.toHaveURL(/convite=/);
  await page.getByPlaceholder("seu@email.com").fill(email);
  await expect(page.getByPlaceholder("Mínimo 8 caracteres")).toHaveCount(0);
  await page.getByRole("button", { name: "Receber e-mail de ativação" }).click();
  await expect(page.getByText("Enviamos um e-mail para você")).toBeVisible();
}
async function criarSenha(page, senha) {
  await expect(page.getByText("Crie sua senha")).toBeVisible();
  await page.getByPlaceholder("Mínimo 8 caracteres").fill(senha);
  await page.getByPlaceholder("Repita a senha").fill(senha);
  await page.getByRole("button", { name: "Criar senha" }).click();
}
const entrar = async (email, senha) => (await cliente().auth.signInWithPassword({ email, password: senha })).error?.code ?? "ok";
const INTRUSO = `Intruso-${RUN}-aA1!`;

test.beforeAll(() => {
  sql(`update public.tenants set config = jsonb_set(coalesce(config,'{}'::jsonb),'{modulos}', coalesce(config->'modulos','{}'::jsonb) || '{"rh":true}') where slug like 'kora-stg-%'`);
});

test("RH-01 cadastro público desligado e confirmação de e-mail ligada", configuracaoPiloto);

test("RH-02 gestor cadastra professor, recebe convite e reemite; tela não anuncia acesso ativo", async ({ page }) => {
  await abrirRH(page);
  await cadastrar(page, P1);
  await linha(page, P1.nome).getByRole("button", { name: "Dar acesso de professor" }).click();
  await expect(codigo(page)).toContainText("#/primeiro-acesso?convite=");
  const primeiro = await codigo(page).innerText();
  await expect(page.getByRole("status")).toContainText("acesso ainda não ativado");
  await expect(linha(page, P1.nome)).toContainText("Acesso: aguardando ativação");
  page.once("dialog", (d) => d.accept());
  await linha(page, P1.nome).getByRole("button", { name: "Emitir novo convite" }).click();
  await expect(codigo(page)).toBeVisible();
  await expect(codigo(page)).not.toHaveText(primeiro);
  st.link = await codigo(page).innerText();
  expect(await ativar({ email: P1.email, senha: SENHA, convite: token(primeiro) })).toEqual({ status: 403, corpo: { erro: "convite invalido" } });
});

test("RH-03 convite expirado, e-mail divergente e token inventado são recusados; reemissão resolve o expirado", async () => {
  const uid = sql(`select id from public.usuarios where email='${P1.email}'`);
  expect(await ativar({ email: "outro@kora-staging.invalid", senha: SENHA, convite: token(st.link) })).toEqual({ status: 403, corpo: { erro: "cadastro ausente ou ambiguo" } });
  expect((await ativar({ email: P1.email, senha: SENHA, convite: "a".repeat(64) })).status).toBe(403);
  sql(`update public.usuario_vinculo_convites set expires_at = now() - interval '1 minute' where usuario_id='${uid}'`);
  expect(await ativar({ email: P1.email, senha: SENHA, convite: token(st.link) })).toEqual({ status: 403, corpo: { erro: "convite invalido" } });
  expect(sql(`select count(*) from auth.users where email='${P1.email}'`)).toBe("0");
  const { data, error } = await (await como(M.users.gestorA.email)).rpc("criar_convite_vinculo", { p_usuario_id: uid });
  expect(error).toBeNull();
  st.link = st.link.split("convite=")[0] + "convite=" + data;
});

test("RH-04 convite interceptado não define senha; professor prova o e-mail, cria a senha e vê apenas o que lhe foi atribuído", async ({ browser }) => {
  const ctx = await browser.newContext();
  const p = await ctx.newPage();
  // Convite interceptado: quem tem o link e o e-mail tenta impor a própria senha.
  expect((await ativar({ email: P1.email, senha: INTRUSO, convite: token(st.link) })).corpo).toEqual({ estado: "confirmacao_enviada" });
  await pedirEmail(p, st.link, P1.email);
  expect(await entrar(P1.email, INTRUSO)).toBe("invalid_credentials");
  expect(sql(`select (u.auth_user_id is null) || '|' || (a.email_confirmed_at is null) from public.usuarios u, auth.users a where u.email='${P1.email}' and a.email='${P1.email}'`)).toBe("true|true");
  await p.goto(await linkDeConfirmacao(P1.email)); // dono da caixa de e-mail
  await expect(p.getByText("Crie sua senha")).toBeVisible();
  // E-mail confirmado, senha ainda não criada: ninguém entra por senha e nada foi vinculado.
  expect(await entrar(P1.email, INTRUSO)).toBe("invalid_credentials");
  expect((await ativar({ email: P1.email, senha: INTRUSO, convite: token(st.link) })).corpo).toEqual({ estado: "conta_existente" });
  expect(sql(`select auth_user_id is null from public.usuarios where email='${P1.email}'`)).toBe("t");
  await criarSenha(p, SENHA);
  await expect(p.getByText("Portal do professor")).toBeVisible();
  expect(await entrar(P1.email, INTRUSO)).toBe("invalid_credentials");
  await p.getByRole("button", { name: "Sair" }).click();
  await preencherLogin(p, P1.email, SENHA);
  await expect(p.getByText("Portal do professor")).toBeVisible();
  await expect(p.getByText("Nenhuma turma atribuída a você ainda", { exact: false })).toBeVisible();
  expect(sql(`select perfil || '|' || tenant_id || '|' || (auth_user_id is not null) from public.usuarios where email='${P1.email}'`)).toBe(`professor|${M.tenants.A.id}|true`);
  st.prof = ctx; st.page = p;
});

test("RH-05 gestor vê acesso ativo e atribui turma; professor sai, entra de novo e vê só essa turma", async ({ page }) => {
  await abrirRH(page);
  await expect(linha(page, P1.nome)).toContainText("Acesso: ativo");
  await expect(linha(page, P1.nome).getByRole("button", { name: "Emitir novo convite" })).toHaveCount(0);
  await linha(page, P1.nome).getByRole("button", { name: "Vincular às turmas" }).click();
  const painel = page.getByText("Atribuição professor ↔ turma ↔ disciplina", { exact: true }).locator("xpath=..");
  const s = painel.locator("select");
  await expect(s.nth(0).locator("option:checked")).toHaveText(P1.nome);
  await s.nth(1).selectOption({ label: M.turmas.A1.nome });
  await expect(s.nth(2).locator("option", { hasText: M.disciplinas.A.nome })).toHaveCount(1);
  await s.nth(2).selectOption({ label: M.disciplinas.A.nome });
  await painel.getByRole("button", { name: "Atribuir" }).click();
  await expect(page.getByText("Atribuição criada ✓")).toBeVisible();

  const p = st.page;
  await p.getByRole("button", { name: "Sair" }).click();
  await expect(p.getByText("Entrar na plataforma")).toBeVisible();
  await preencherLogin(p, P1.email, SENHA);
  await expect(p.getByRole("button").filter({ hasText: M.turmas.A1.nome })).toHaveCount(1);
  const texto = await p.locator("body").innerText();
  for (const n of [M.turmas.A2.nome, M.turmas.B1.nome, M.disciplinas.B.nome]) expect(texto).not.toContain(n);
  await st.prof.close();
});

test("RH-06 convite usado é recusado e as escolas continuam isoladas", async () => {
  expect(await ativar({ email: P1.email, senha: SENHA, convite: token(st.link) })).toEqual({ status: 403, corpo: { erro: "convite invalido" } });
  const professor = await como(P1.email, SENHA);
  const { data: minhas, error } = await professor.rpc("my_teacher_assignments");
  expect(error).toBeNull();
  expect(minhas).toHaveLength(1);
  for (const t of ["turmas", "usuarios", "matriculas", "colaboradores"]) {
    const { data, error: e } = await professor.from(t).select("id").eq("tenant_id", M.tenants.B.id);
    expect(e, `erro ao ler ${t}`).toBeNull();
    expect(data, `professor A lendo ${t} de B`).toEqual([]);
  }
  expect((await professor.from("usuario_vinculo_convites").select("usuario_id")).error?.code).toBe("42501");
  const uid = sql(`select id from public.usuarios where email='${P1.email}'`);
  const gb = await como(M.users.gestorB.email);
  for (const t of ["colaboradores", "usuarios"]) {
    const { data, error: e } = await gb.from(t).select("id").eq("tenant_id", M.tenants.A.id);
    expect(e).toBeNull();
    expect(data).toEqual([]);
  }
  expect((await gb.rpc("criar_convite_vinculo", { p_usuario_id: uid })).error?.code).toBe("42501");
  expect((await gb.rpc("create_teacher_assignment", { p_teacher_user_id: uid, p_class_id: M.turmas.B1.id, p_subject_id: M.disciplinas.B.id })).error?.code).toBe("23514");
});

test("RH-07 e-mail de aluno ou gestor é recusado sem converter o perfil", async ({ page }) => {
  await abrirRH(page);
  for (const alias of ["alunoA2", "gestorA"]) {
    const u = M.users[alias];
    const nome = `RH Conflito ${alias}`;
    await cadastrar(page, { nome, email: u.email.toUpperCase() });
    await linha(page, nome).getByRole("button", { name: "Dar acesso de professor" }).click();
    await expect(page.getByText("já é usado por outro perfil", { exact: false })).toBeVisible();
    await expect(codigo(page)).toHaveCount(0);
    expect(sql(`select perfil from public.usuarios where id='${u.id}'`)).toBe(u.perfil);
    expect(sql(`select usuario_id is null from public.colaboradores where nome='${nome}'`)).toBe("t");
  }
});

test("RH-08 confirmação aberta em outro navegador não cria escola; reabrir o convite conclui", async ({ page, browser }) => {
  await abrirRH(page);
  await cadastrar(page, P2);
  await linha(page, P2.nome).getByRole("button", { name: "Dar acesso de professor" }).click();
  const link = await codigo(page).innerText();
  const a = await browser.newContext();
  const pa = await a.newPage();
  await pedirEmail(pa, link, P2.email);
  await a.close();
  const b = await browser.newContext();
  const pb = await b.newPage();
  await pb.goto(await linkDeConfirmacao(P2.email));
  await criarSenha(pb, SENHA);
  await expect(pb.getByText("Falta concluir o vínculo com a escola", { exact: false })).toBeVisible();
  await pb.getByRole("button", { name: "Voltar ao login" }).click();
  await expect(pb.getByText("Entrar na plataforma")).toBeVisible();
  await pb.goto(link); // mesma aba: só o fragmento muda
  await expect(pb).not.toHaveURL(/convite=/);
  await pb.getByRole("button", { name: "Voltar ao login" }).click();
  await preencherLogin(pb, P2.email, SENHA);
  await expect(pb.getByText("Portal do professor")).toBeVisible();
  await b.close();
});

test("RH-10 e-mail digitado errado é corrigido no RH; confirmação em nova aba conclui sem erro", async ({ page, browser }) => {
  await abrirRH(page);
  const errado = P3.email.replace("rh-prof", "rh-porf");
  await cadastrar(page, { nome: P3.nome, email: errado });
  await linha(page, P3.nome).getByRole("button", { name: "Dar acesso de professor" }).click();
  await expect(codigo(page)).toBeVisible();
  const editar = async (email) => {
    await linha(page, P3.nome).getByRole("button", { name: "Editar" }).click();
    await page.getByPlaceholder("colaborador@exemplo.com").fill(email);
    await page.locator("form button[type=submit]").click();
    await expect(page.getByPlaceholder("colaborador@exemplo.com")).toHaveCount(0);
    page.once("dialog", (d) => d.accept());
    await linha(page, P3.nome).getByRole("button", { name: "Emitir novo convite" }).click();
  };
  // E-mail de outro cadastro: recusado, sem convite e sem mudar ninguém.
  await editar(M.users.alunoA2.email);
  await expect(page.getByText("já é usado por outro cadastro", { exact: false })).toBeVisible();
  await expect(codigo(page)).toHaveCount(0);
  expect(sql(`select email from public.usuarios where nome='${P3.nome}'`)).toBe(errado);
  await editar(P3.email);
  await expect(codigo(page)).toBeVisible();
  const link = await codigo(page).innerText();

  const ctx = await browser.newContext();
  const original = await ctx.newPage();
  await pedirEmail(original, link, P3.email);
  const nova = await ctx.newPage();
  await nova.goto(await linkDeConfirmacao(P3.email));
  await criarSenha(nova, SENHA);
  await expect(nova.getByText("Portal do professor")).toBeVisible({ timeout: 15_000 });
  await expect(original.getByText("Portal do professor")).toBeVisible({ timeout: 15_000 });
  await expect(nova.getByText("Falta concluir o vínculo", { exact: false })).toHaveCount(0);
  await ctx.close();
});

test("RH-11 pedidos simultâneos, senha plantada, link antigo e vínculo concorrente", async () => {
  const g = await como(M.users.gestorA.email);
  const novo = await g.from("usuarios").insert({ tenant_id: M.tenants.A.id, perfil: "professor", ...P4 }).select("id").single();
  expect(novo.error).toBeNull();
  const conv = await g.rpc("criar_convite_vinculo", { p_usuario_id: novo.data.id });
  expect(conv.error).toBeNull();
  const pedido = { email: P4.email, senha: INTRUSO, convite: conv.data };
  const respostas = await Promise.all([ativar(pedido), ativar(pedido), ativar(pedido)]);
  for (const r of respostas) expect([200, 500]).toContain(r.status); // disputa na criação falha fechada
  expect(await ativar(pedido)).toEqual({ status: 200, corpo: { estado: "confirmacao_enviada" } });
  expect(sql(`select count(*) from auth.users where email='${P4.email}'`)).toBe("1");
  expect(await entrar(P4.email, INTRUSO)).toBe("invalid_credentials");
  const antigo = await linkDeConfirmacao(P4.email);
  // Identidade não confirmada com senha definida por terceiro antes desta correção.
  sql(`update auth.users set encrypted_password = extensions.crypt('${INTRUSO}', extensions.gen_salt('bf')) where email='${P4.email}'`);
  expect(await entrar(P4.email, INTRUSO)).toBe("email_not_confirmed");
  expect((await ativar(pedido)).corpo).toEqual({ estado: "confirmacao_enviada" });
  expect(await entrar(P4.email, INTRUSO)).toBe("invalid_credentials");
  let atual = antigo;
  await expect.poll(async () => (atual = await linkDeConfirmacao(P4.email))).not.toBe(antigo);
  const abrir = async (l) => (await fetch(l, { redirect: "manual" })).headers.get("location");
  expect(await abrir(antigo)).toContain("error=");
  const destino = await abrir(atual);
  const sessao = new URLSearchParams(new URL(destino).hash.slice(1));
  expect(sessao.get("access_token")).toBeTruthy();
  expect(await abrir(atual), "link do e-mail é de uso único").toContain("error=");
  expect(await entrar(P4.email, INTRUSO)).toBe("invalid_credentials");
  const dono = cliente();
  expect((await dono.auth.setSession({ access_token: sessao.get("access_token"), refresh_token: sessao.get("refresh_token") })).error).toBeNull();
  expect((await dono.auth.updateUser({ password: SENHA })).error).toBeNull();
  const vinculos = await Promise.all([1, 2].map(() => dono.rpc("vincular_minha_conta", { p_convite: conv.data })));
  expect(vinculos.filter((v) => !v.error)).toHaveLength(1);
  expect(vinculos.find((v) => v.error).error.code).toBe("42501");
  expect(await ativar(pedido)).toEqual({ status: 403, corpo: { erro: "convite invalido" } });
  expect(await entrar(P4.email, SENHA)).toBe("ok");
});

test("RH-12 aluno e responsável concluem o primeiro acesso pelo mesmo caminho", async ({ browser }) => {
  const g = await como(M.users.gestorA.email);
  for (const perfil of ["aluno", "responsavel"]) {
    const email = `rh-${perfil}-${RUN}@kora-staging.invalid`;
    const novo = await g.from("usuarios").insert({ tenant_id: M.tenants.A.id, perfil, nome: `RH ${perfil}`, email }).select("id").single();
    expect(novo.error, perfil).toBeNull();
    const conv = await g.rpc("criar_convite_vinculo", { p_usuario_id: novo.data.id });
    expect(conv.error, perfil).toBeNull();
    const ctx = await browser.newContext();
    const p = await ctx.newPage();
    await pedirEmail(p, st.link.split("convite=")[0] + "convite=" + conv.data, email);
    await p.goto(await linkDeConfirmacao(email));
    await criarSenha(p, SENHA);
    await expect.poll(() => sql(`select perfil || '|' || (auth_user_id is not null) from public.usuarios where id='${novo.data.id}'`)).toBe(`${perfil}|true`);
    await expect(p.getByRole("button", { name: "Sair" }).first()).toBeVisible();
    expect(await entrar(email, SENHA)).toBe("ok");
    await ctx.close();
  }
});

test("RH-09 ao final, cadastro público e confirmação continuam como no piloto", configuracaoPiloto);
