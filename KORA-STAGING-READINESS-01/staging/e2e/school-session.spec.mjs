// E2E-UI — smoke de interface com sessão REAL do stack descartável.
// Escopo: prova que a UI autentica, mantém sessão após recarregar, encerra sessão e não
// renderiza dados do outro tenant nas telas iniciais. NÃO substitui as suítes de API:
// ausência de dado na tela não prova autorização (o controle é provado em tests/0x).
import { test, expect } from "@playwright/test";
import { readFileSync } from "node:fs";

const M = JSON.parse(readFileSync(new URL("../fixtures/fixture-manifest.json", import.meta.url), "utf8"));
const PASSWORD = process.env.KORA_STG_FIXTURE_PASSWORD;
const FORBIDDEN_FOR_A = [M.tenants.B.nome, M.users.alunoB1.nome, M.users.gestorB.nome, "Turma B1", M.cursos.B.nome];

async function login(page, alias) {
  await page.goto("./");
  await expect(page.getByText("Entrar na plataforma")).toBeVisible();
  await page.getByPlaceholder("voce@exemplo.com").first().fill(M.users[alias].email);
  await page.getByPlaceholder("••••••••").fill(PASSWORD);
  await page.getByRole("button", { name: "Entrar", exact: true }).click();
  await expect(page.getByText("Entrar na plataforma")).toBeHidden({ timeout: 20_000 });
}

async function assertNoTenantBText(page) {
  await page.waitForLoadState("networkidle");
  const text = await page.locator("body").innerText();
  for (const s of FORBIDDEN_FOR_A) expect(text, `UI de A exibiu "${s}"`).not.toContain(s);
}

// PILOT-READINESS-01 — diagnóstico do E2E-01. Registra, sem segredos: URL/rota, textos de
// estado visíveis, mensagens do console e respostas REST/Auth (método, caminho sem query,
// status, nº de linhas). Nunca grava headers, corpo de requisição ou tokens.
const DIAG_DIR = process.env.KORA_STG_DIAG_DIR || "../reports/diag";
const REPORT_DIR = process.env.KORA_STG_REPORT_DIR || "../reports";
function coletor(page) {
  const ev = { console: [], rede: [] };
  page.on("console", (m) => { if (["error", "warning"].includes(m.type())) ev.console.push(`${m.type()}: ${m.text().slice(0, 300)}`); });
  page.on("pageerror", (e) => ev.console.push(`pageerror: ${String(e.message).slice(0, 300)}`));
  page.on("response", async (r) => {
    const u = new URL(r.url());
    if (!/\/(rest|auth)\/v1\//.test(u.pathname)) return;
    let linhas = null;
    if (u.pathname.startsWith("/rest/") && r.request().method() === "GET") {
      try { const b = await r.json(); linhas = Array.isArray(b) ? b.length : (b && typeof b === "object" ? 1 : null); } catch { /* sem corpo JSON */ }
    }
    ev.rede.push(`${r.request().method()} ${u.pathname} -> ${r.status()}${linhas === null ? "" : ` (${linhas} linha(s))`}`);
  });
  return ev;
}
async function registrar(page, ev, nome) {
  const { mkdirSync, writeFileSync } = await import("node:fs");
  mkdirSync(DIAG_DIR, { recursive: true }); mkdirSync(REPORT_DIR, { recursive: true });
  await page.screenshot({ path: `${DIAG_DIR}/${nome}.png`, fullPage: true });
  const visivel = async (t) => (await page.getByText(t, { exact: false }).count()) > 0;
  const estado = {
    rota: new URL(page.url()).pathname + new URL(page.url()).hash,
    tela_login: await visivel("Entrar na plataforma"),
    carregando: await visivel("Carregando seu portal"),
    aceite_pendente: await visivel("Antes de começar"),
    erro_aceite: await visivel("Não foi possível verificar seus termos"),
    saudacao: await visivel("Olá, Aluno!"),
    sem_matricula: await visivel("Nenhuma matrícula ativa"),
    sessao_local: await page.evaluate(() => Object.keys(localStorage).some((k) => k.startsWith("sb-") && k.endsWith("-auth-token"))),
  };
  const txt = [`E2E diagnóstico ${nome}`, `estado: ${JSON.stringify(estado)}`, "console:", ...ev.console.map((l) => `  ${l}`), "rede:", ...ev.rede.map((l) => `  ${l}`)].join("\n");
  writeFileSync(`${REPORT_DIR}/e2e-diag-${nome}.txt`, txt + "\n");
  console.log(txt);
  return estado;
}

// Fluxo real do primeiro acesso: com seed sintético sem aceites, o produto exige o aceite de
// LGPD e contrato (AceiteScreen) antes do portal. O teste prova essa barreira, registra o
// aceite pela tela, chega à saudação e confere que o aceite persiste após recarregar.
test("E2E-01 aluno A1: aceite no primeiro acesso, portal, sessão e aceite persistem após reload, sem dados de B", async ({ page }) => {
  test.skip(!PASSWORD, "KORA_STG_FIXTURE_PASSWORD ausente (NOT RUN)");
  const ev = coletor(page);
  await login(page, "alunoA1");
  // Espera um estado final da tela (sem falhar aqui, para registrar o diagnóstico em qualquer caso).
  await page.waitForFunction(() => /Antes de começar|Olá, Aluno!|Não foi possível verificar|Nenhuma matrícula ativa/.test(document.body.innerText), null, { timeout: 20_000 }).catch(() => {});
  const inicial = await registrar(page, ev, "e2e01-apos-login");
  expect(inicial.erro_aceite, "verificação de aceite falhou (ver e2e-diag)").toBe(false);
  expect(inicial.aceite_pendente, "primeiro acesso sem aceite deve exigir LGPD + contrato").toBe(true);
  await expect(page.getByText("Olá, Aluno!")).toHaveCount(0);
  const aceitar = page.getByRole("button", { name: "Aceitar e continuar" });
  await expect(aceitar).toBeDisabled();
  const caixas = page.locator('input[type="checkbox"]');
  await expect(caixas).toHaveCount(2, { timeout: 15_000 });
  await caixas.nth(0).check();
  await expect(aceitar).toBeDisabled();
  await caixas.nth(1).check();
  await aceitar.click();
  await expect(page.getByText("Olá, Aluno!")).toBeVisible({ timeout: 20_000 });
  await assertNoTenantBText(page);
  await page.reload();
  await expect(page.getByText("Olá, Aluno!")).toBeVisible({ timeout: 20_000 });
  const final = await registrar(page, ev, "e2e01-apos-reload");
  expect(final.aceite_pendente, "aceite deveria persistir após reload").toBe(false);
  expect(final.sessao_local).toBe(true);
  await assertNoTenantBText(page);
});

test("E2E-02 gestor A: painel sem dados de B; sessão removida volta ao login", async ({ page }) => {
  test.skip(!PASSWORD, "KORA_STG_FIXTURE_PASSWORD ausente (NOT RUN)");
  await login(page, "gestorA");
  await expect(page.getByText("Gestor · Gestor")).toBeVisible({ timeout: 20_000 });
  await assertNoTenantBText(page);
  await page.evaluate(() => { for (const k of Object.keys(localStorage)) if (k.startsWith("sb-")) localStorage.removeItem(k); });
  await page.reload();
  await expect(page.getByText("Entrar na plataforma")).toBeVisible({ timeout: 20_000 });
});

test("E2E-03 senha errada mostra erro e não autentica", async ({ page }) => {
  await page.goto("./");
  await page.getByPlaceholder("voce@exemplo.com").first().fill(M.users.alunoA1.email);
  await page.getByPlaceholder("••••••••").fill("senha-incorreta-STG-000");
  await page.getByRole("button", { name: "Entrar", exact: true }).click();
  await expect(page.getByText("Entrar na plataforma")).toBeVisible();
  await expect(page.getByText("Olá, Aluno!")).toHaveCount(0);
});
