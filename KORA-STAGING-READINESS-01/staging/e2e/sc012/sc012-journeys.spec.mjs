// PKG-3 — jornadas de INTERFACE de notas e boletim (SC-012) no app real (vite preview)
// contra o stack descartável. Roda depois de tests/sc012 (API), que cria o ano
// "PKG-3 UI 2040" com "PKG-3 Turma UI" (1 estudante, P1 fechado com nota 5, P2 aberto,
// professor A2 atribuído). A autorização é provada nas suítes de API e SQL.
import { test, expect } from "@playwright/test";
import { readFileSync } from "node:fs";

const M = JSON.parse(readFileSync(new URL("../../fixtures/fixture-manifest.json", import.meta.url), "utf8"));
const PASSWORD = process.env.KORA_STG_FIXTURE_PASSWORD;
const ANO = "PKG-3 UI 2040";
const TURMA = "PKG-3 Turma UI";
const ALUNO = "PKG-3 Turma UI Estudante 1";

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

async function escolher(select, prefixo) {
  await expect(select.locator("option", { hasText: prefixo }).first()).toBeAttached({ timeout: 20_000 });
  const valor = await select.locator("option").evaluateAll((opts, p) => (opts.find((o) => o.textContent.trim().startsWith(p)) || {}).value, prefixo);
  expect(valor, `opção "${prefixo}"`).toBeTruthy();
  await select.selectOption(valor);
}

test("UI-N1 professor atribuído lança nota no diário; período fechado bloqueado", async ({ page }) => {
  await login(page, "profA2");
  await page.getByRole("button", { name: new RegExp(TURMA) }).click();
  await page.getByRole("button", { name: "Notas", exact: true }).click();
  await expect(page.getByTestId("diario-notas")).toBeVisible({ timeout: 20_000 });
  await expect(page.getByTestId("diario-periodo")).toHaveValue(/.+/);
  await expect(page.getByTestId("diario-periodo").locator("option:checked")).toHaveText("2º semestre");
  await page.getByTestId("diario-instrumento").fill("Prova UI");
  await page.getByTestId(`diario-nota-${ALUNO}`).fill("8,5");
  const rpc = page.waitForResponse((r) => r.url().includes("/rest/v1/rpc/lancar_nota"));
  await page.getByTestId("diario-salvar").click();
  expect((await rpc).status(), "lancar_nota").toBe(200);
  await expect(page.getByTestId(`diario-linha-${ALUNO}`)).toContainText("Prova UI: 8,50", { timeout: 15_000 });
  await escolher(page.getByTestId("diario-periodo"), "1º semestre");
  await expect(page.getByText("Período fechado: alterações só pela gestão, com justificativa.")).toBeVisible();
  await expect(page.getByTestId("diario-salvar")).toHaveCount(0);
  await expect(page.getByTestId(`diario-linha-${ALUNO}`)).toContainText("Prova UI P1: 5,00");
});

test("UI-N2 gestão vê boletim e corrige nota fechada com justificativa (trilha)", async ({ page }) => {
  await login(page, "gestorA");
  await page.getByTestId("aba-notas-boletins").click();
  await escolher(page.getByTestId("gestao-notas-ano"), ANO);
  await escolher(page.getByTestId("gestao-notas-turma"), TURMA);
  await expect(page.getByTestId("periodo-fechado-1º semestre")).toBeVisible({ timeout: 15_000 });
  await expect(page.getByTestId("fechar-2º semestre")).toBeVisible();
  await escolher(page.getByTestId("gestao-notas-matricula"), ALUNO);
  await expect(page.getByTestId("boletim")).toContainText(ALUNO, { timeout: 15_000 });
  await expect(page.getByTestId("boletim-resultado")).toContainText("Ano letivo em curso");
  await escolher(page.getByTestId("correcao-nota"), "Prova UI P1");
  await page.getByTestId("correcao-valor").fill("6");
  await page.getByTestId("correcao-justificativa").fill("Revisão da prova solicitada pela família");
  const rpc = page.waitForResponse((r) => r.url().includes("/rest/v1/rpc/corrigir_nota_fechada"));
  await page.getByTestId("correcao-salvar").click();
  expect((await rpc).status(), "corrigir_nota_fechada").toBe(200);
  await expect(page.getByTestId("correcao-trilha")).toContainText("5,00 → 6,00 · Revisão da prova solicitada pela família", { timeout: 15_000 });
  await expect(page.getByTestId(`boletim-linha-${M.disciplinas.A.nome}`).getByTestId("boletim-media-periodo").first()).toContainText("6,00");
});

test("UI-N3 gestor B não vê anos, turmas, estudantes nem boletins da Escola A", async ({ page }) => {
  await login(page, "gestorB");
  await page.getByTestId("aba-notas-boletins").click();
  await page.waitForLoadState("networkidle");
  const text = await page.locator("body").innerText();
  for (const s of [ANO, "PKG-3", ALUNO, "PKG-3 API 2039"]) expect(text, `gestor B exibiu "${s}"`).not.toContain(s);
});
