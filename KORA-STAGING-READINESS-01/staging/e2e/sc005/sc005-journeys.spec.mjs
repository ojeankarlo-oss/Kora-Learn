// PR-PILOT-01 — jornadas de INTERFACE do SC-005 + criação de turmas no app real (vite preview)
// contra o stack Supabase descartável. Sessões reais (GoTrue). Roda depois de tests/sc005 (API).
// O que a tela mostra não prova autorização: o controle é provado na suíte de API e no QA SQL.
// Aqui se prova o critério 10: a interface do gestor cria e lista turmas pelo backend oficial.
import { test, expect } from "@playwright/test";
import { readFileSync } from "node:fs";

const M = JSON.parse(readFileSync(new URL("../../fixtures/fixture-manifest.json", import.meta.url), "utf8"));
const PASSWORD = process.env.KORA_STG_FIXTURE_PASSWORD;
const ANO = "PR-PILOT-01 UI 2032";
const TURMA = "PR-PILOT-01 7º Ano UI";
const NOMES_B = [M.tenants.B.nome, M.users.gestorB.nome, M.turmas.B1.nome, M.cursos.B.nome, M.unidades.B.nome];

test.describe.configure({ mode: "serial" });
test.skip(!PASSWORD, "KORA_STG_FIXTURE_PASSWORD ausente (NOT RUN)");

async function login(page, alias) {
  await page.goto("./");
  await expect(page.getByText("Entrar na plataforma")).toBeVisible();
  await page.getByPlaceholder("voce@exemplo.com").first().fill(M.users[alias].email);
  await page.getByPlaceholder("••••••••").fill(PASSWORD);
  await page.getByRole("button", { name: "Entrar", exact: true }).click();
  await expect(page.getByText("Entrar na plataforma")).toBeHidden({ timeout: 20_000 });
}

async function abrirAba(page) {
  await page.getByRole("button", { name: "Ano letivo e turmas", exact: true }).click();
  await expect(page.getByText("Carregando anos letivos...")).toHaveCount(0, { timeout: 20_000 });
}

async function selecionarAno(page, nome) {
  const select = page.getByLabel("Ano letivo", { exact: true });
  const valor = await select.locator("option").evaluateAll((opts, n) =>
    (opts.find((o) => o.textContent.trim().startsWith(n)) || {}).value, nome);
  expect(valor, `opção do ano ${nome}`).toBeTruthy();
  await select.selectOption(valor);
}

test("UI-S1 gestor A cria ano letivo e período pela tela", async ({ page }) => {
  await login(page, "gestorA");
  await expect(page.getByText("Gestor · Gestor")).toBeVisible({ timeout: 20_000 });
  await abrirAba(page);
  await page.getByLabel("Nome do ano letivo").fill(ANO);
  await page.getByLabel("Início do ano letivo").fill("2032-02-01");
  await page.getByLabel("Término do ano letivo").fill("2032-12-15");
  await page.getByLabel("Divisão do ano letivo").selectOption("bimestral");
  const rpc = page.waitForResponse((r) => r.url().includes("/rest/v1/rpc/criar_ano_letivo"));
  await page.getByRole("button", { name: "Criar ano letivo" }).click();
  expect((await rpc).status(), "criar_ano_letivo pela RPC oficial").toBe(200);
  await expect(page.getByText("Ano letivo criado ✓")).toBeVisible({ timeout: 15_000 });
  await selecionarAno(page, ANO);
  await expect(page.getByLabel("Nome do período")).toHaveValue("1º bimestre", { timeout: 15_000 });
  await page.getByLabel("Início do período").fill("2032-02-01");
  await page.getByLabel("Término do período").fill("2032-04-15");
  const per = page.waitForResponse((r) => r.url().includes("/rest/v1/rpc/criar_periodo_letivo"));
  await page.getByRole("button", { name: /Adicionar período/ }).click();
  expect((await per).status(), "criar_periodo_letivo").toBe(200);
  await expect(page.getByText("Período criado ✓")).toBeVisible({ timeout: 15_000 });
  await expect(page.getByText("1. 1º bimestre")).toBeVisible();
  await expect(page.getByLabel("Nome do período")).toHaveValue("2º bimestre");
});

test("UI-S2 gestor A cria e lista turma; duplicada recebe mensagem clara", async ({ page }) => {
  await login(page, "gestorA");
  await abrirAba(page);
  await selecionarAno(page, ANO);
  await page.getByLabel("Nome da turma").fill(TURMA);
  await page.getByLabel("Curso da turma").selectOption({ label: M.cursos.A.nome });
  await page.getByLabel("Unidade da turma").selectOption({ label: M.unidades.A.nome });
  await expect(page.getByLabel("Curso da turma").locator("option", { hasText: M.cursos.B.nome })).toHaveCount(0);
  await expect(page.getByLabel("Unidade da turma").locator("option", { hasText: M.unidades.B.nome })).toHaveCount(0);
  const rpc = page.waitForResponse((r) => r.url().includes("/rest/v1/rpc/criar_turma"));
  await page.getByRole("button", { name: "Criar turma" }).click();
  expect((await rpc).status(), "criar_turma pela RPC oficial").toBe(200);
  await expect(page.getByText("Turma criada ✓")).toBeVisible({ timeout: 15_000 });
  const lista = page.getByLabel("Turmas do ano letivo");
  await expect(lista.getByText(TURMA)).toBeVisible({ timeout: 15_000 });
  await expect(lista).toContainText(M.cursos.A.nome);
  await expect(lista).toContainText(M.unidades.A.nome);
  // Duplicada (mesmo ano, curso e unidade; caixa diferente): o banco recusa e a tela explica.
  await page.getByLabel("Nome da turma").fill(TURMA.toUpperCase());
  await page.getByRole("button", { name: "Criar turma" }).click();
  await expect(page.getByText("Já existe uma turma com esse nome neste ano letivo, curso e unidade.")).toBeVisible({ timeout: 15_000 });
  await expect(lista.getByText(TURMA, { exact: false })).toHaveCount(1);
});

test("UI-S3 turma nova aparece para atribuição canônica sem professor atribuído", async ({ page }) => {
  await login(page, "gestorA");
  await page.getByRole("button", { name: "Configurações", exact: true }).click();
  const painel = page.getByText("Atribuição professor ↔ turma ↔ disciplina", { exact: true }).locator("xpath=..");
  await expect(page.getByText("Carregando atribuições...")).toHaveCount(0, { timeout: 20_000 });
  await expect(painel.locator("select").nth(1).locator("option", { hasText: TURMA })).toHaveCount(1, { timeout: 15_000 });
  // Nenhuma atribuição ativa nasceu com a turma.
  await expect(painel.locator("div").filter({ hasText: `→ ${TURMA} /` })).toHaveCount(0);
});

test("UI-S4 gestor B não vê o ano nem a turma da Escola A", async ({ page }) => {
  await login(page, "gestorB");
  await abrirAba(page);
  await page.waitForLoadState("networkidle");
  const text = await page.locator("body").innerText();
  expect(text).not.toContain(ANO);
  expect(text).not.toContain(TURMA);
});

test("UI-S5 gestor A não vê dados da Escola B na aba", async ({ page }) => {
  await login(page, "gestorA");
  await abrirAba(page);
  await selecionarAno(page, ANO);
  await page.waitForLoadState("networkidle");
  const text = await page.locator("body").innerText();
  for (const s of NOMES_B) expect(text, `gestor A exibiu "${s}"`).not.toContain(s);
});

// ---- P2 remediation (auditoria Manus)
test("UI-S6 gestor A cria calendário EJA simultâneo ao regular pela tela", async ({ page }) => {
  await login(page, "gestorA");
  await abrirAba(page);
  await page.getByLabel("Nome do ano letivo").fill(`${ANO} EJA`);
  await page.getByLabel("Início do ano letivo").fill("2032-01-20");
  await page.getByLabel("Término do ano letivo").fill("2032-12-20");
  await page.getByLabel("Divisão do ano letivo").selectOption("semestral");
  await page.getByLabel("Oferta do ano letivo").selectOption("eja");
  await page.getByRole("button", { name: "Criar ano letivo" }).click();
  await expect(page.getByText("Ano letivo criado ✓")).toBeVisible({ timeout: 15_000 });
  const opcoes = await page.getByLabel("Ano letivo", { exact: true }).locator("option").allTextContents();
  expect(opcoes.some((t) => t.startsWith(`${ANO} EJA · EJA`)), opcoes.join(" | ")).toBeTruthy();
  expect(opcoes.some((t) => t.startsWith(`${ANO} · Ensino regular`)), opcoes.join(" | ")).toBeTruthy();
  // Segundo EJA sobreposto: o banco recusa e a tela explica.
  await page.getByLabel("Nome do ano letivo").fill(`${ANO} EJA bis`);
  await page.getByLabel("Início do ano letivo").fill("2032-06-01");
  await page.getByLabel("Término do ano letivo").fill("2032-07-01");
  await page.getByLabel("Oferta do ano letivo").selectOption("eja");
  await page.getByRole("button", { name: "Criar ano letivo" }).click();
  await expect(page.getByText("As datas se sobrepõem a outro ano letivo da mesma oferta nesta escola.")).toBeVisible({ timeout: 15_000 });
});

test("UI-S7 gestor A corrige período e ano em planejamento; após iniciar não há correção", async ({ page }) => {
  await login(page, "gestorA");
  await abrirAba(page);
  await selecionarAno(page, `${ANO} ·`);
  await page.getByRole("button", { name: "Corrigir 1º bimestre" }).click();
  await page.getByLabel("Corrigir término do período").fill("2032-04-20");
  const rpc = page.waitForResponse((r) => r.url().includes("/rest/v1/rpc/corrigir_periodo_letivo"));
  await page.getByRole("button", { name: "Salvar correção do período" }).click();
  expect((await rpc).status(), "corrigir_periodo_letivo").toBe(200);
  await expect(page.getByText("Período corrigido ✓")).toBeVisible({ timeout: 15_000 });
  await expect(page.getByText("01/02/2032 a 20/04/2032")).toBeVisible();
  await page.getByRole("button", { name: "Corrigir ano letivo" }).click();
  await page.getByLabel("Corrigir término do ano letivo").fill("2032-12-18");
  const rpcAno = page.waitForResponse((r) => r.url().includes("/rest/v1/rpc/corrigir_ano_letivo"));
  await page.getByRole("button", { name: "Salvar correção do ano" }).click();
  expect((await rpcAno).status(), "corrigir_ano_letivo").toBe(200);
  await expect(page.getByText("Ano letivo corrigido ✓")).toBeVisible({ timeout: 15_000 });
  await expect(page.getByText(/01\/02\/2032 a 18\/12\/2032/)).toBeVisible();
  // Correção que deixaria a turma fora do ano: o banco recusa e a tela explica.
  await page.getByRole("button", { name: "Corrigir ano letivo" }).click();
  await page.getByLabel("Corrigir término do ano letivo").fill("2032-10-01");
  await page.getByRole("button", { name: "Salvar correção do ano" }).click();
  await expect(page.getByText("As novas datas deixariam períodos ou turmas fora do ano letivo.")).toBeVisible({ timeout: 15_000 });
  await page.getByRole("button", { name: "Cancelar" }).click();
  page.once("dialog", (d) => d.accept());
  await page.getByRole("button", { name: "Iniciar ano letivo" }).click();
  await expect(page.getByText("Ano letivo em andamento ✓")).toBeVisible({ timeout: 15_000 });
  await expect(page.getByRole("button", { name: "Corrigir ano letivo" })).toHaveCount(0);
  await expect(page.getByRole("button", { name: "Corrigir 1º bimestre" })).toHaveCount(0);
});
