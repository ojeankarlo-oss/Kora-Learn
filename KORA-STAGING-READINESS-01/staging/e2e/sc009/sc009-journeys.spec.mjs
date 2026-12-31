// PKG-2 — jornadas de INTERFACE da matrícula oficial (SC-009) no app real (vite preview)
// contra o stack descartável. Roda depois de tests/sc009 (API), que cria o ano
// "PKG-2 API 2038" com "PKG-2 Turma API" (2/2, lotada) e "PKG-2 Turma UI" (0/1).
// A autorização é provada nas suítes de API e SQL; aqui, a jornada do gestor na tela.
import { test, expect } from "@playwright/test";
import { readFileSync } from "node:fs";

const M = JSON.parse(readFileSync(new URL("../../fixtures/fixture-manifest.json", import.meta.url), "utf8"));
const PASSWORD = process.env.KORA_STG_FIXTURE_PASSWORD;
const RUN = process.env.KORA_STG_RUN_ID || String(Date.now());
const ANO = "PKG-2 API 2038";
const NOME = "PKG-2 Estudante UI";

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

async function abrirMatricula(page) {
  await page.getByRole("button", { name: "Alunos", exact: true }).click();
  await expect(page.getByText("Matrícula oficial")).toBeVisible({ timeout: 20_000 });
  await expect(page.getByText("Carregando...")).toHaveCount(0, { timeout: 20_000 });
}

async function escolher(select, prefixo) {
  const valor = await select.locator("option").evaluateAll((opts, p) => (opts.find((o) => o.textContent.trim().startsWith(p)) || {}).value, prefixo);
  expect(valor, `opção "${prefixo}"`).toBeTruthy();
  await select.selectOption(valor);
}

test("UI-M1 gestor cadastra e matricula estudante novo; convite exibido uma vez; turma fica lotada", async ({ page }) => {
  await login(page, "gestorA");
  await abrirMatricula(page);
  await escolher(page.getByLabel("Ano letivo da matrícula"), ANO);
  const turma = page.getByLabel("Turma da matrícula");
  await expect(turma.locator("option", { hasText: "PKG-2 Turma UI" })).toContainText("0/1 · 1 vaga", { timeout: 15_000 });
  await expect(turma.locator("option", { hasText: "PKG-2 Turma API ·" })).toContainText("2/2 · lotada");
  await escolher(turma, "PKG-2 Turma UI");
  await page.getByRole("button", { name: "Novo estudante" }).click();
  await page.getByLabel("Nome do estudante").fill(NOME);
  await page.getByLabel("E-mail do estudante").fill(`pkg2-ui-${RUN}@kora-staging.invalid`);
  const cad = page.waitForResponse((r) => r.url().includes("/rest/v1/rpc/cadastrar_estudante"));
  const mat = page.waitForResponse((r) => r.url().includes("/rest/v1/rpc/matricular_estudante"));
  await page.getByRole("button", { name: "Cadastrar e matricular" }).click();
  expect((await cad).status(), "cadastrar_estudante").toBe(200);
  expect((await mat).status(), "matricular_estudante").toBe(200);
  await expect(page.getByText("Estudante cadastrado e matriculado ✓")).toBeVisible({ timeout: 15_000 });
  await expect(page.getByRole("status").locator("code")).toContainText("#/primeiro-acesso?convite=");
  await expect(page.getByLabel("Estudantes matriculados na turma")).toContainText(NOME);
  await expect(page.getByLabel("Estudantes matriculados na turma")).toContainText("aguardando primeiro acesso");
  await expect(page.getByLabel("Vagas da turma")).toHaveText("1/1 · lotada");
  await expect(page.getByRole("button", { name: "Cadastrar e matricular" })).toBeDisabled();
});

test("UI-M2 estudante já cadastrado: duplicidade recebe mensagem clara", async ({ page }) => {
  await login(page, "gestorA");
  await abrirMatricula(page);
  await escolher(page.getByLabel("Ano letivo da matrícula"), ANO);
  await escolher(page.getByLabel("Turma da matrícula"), "PKG-2 Turma API B");
  await escolher(page.getByLabel("Estudante da matrícula"), NOME);
  await page.getByRole("button", { name: "Matricular", exact: true }).click();
  await expect(page.getByText("Este estudante já está matriculado em outra turma deste curso neste ano letivo.")).toBeVisible({ timeout: 15_000 });
});

test("UI-M3 gestor B não vê turmas, matrículas nem estudantes da Escola A", async ({ page }) => {
  await login(page, "gestorB");
  await abrirMatricula(page);
  await page.waitForLoadState("networkidle");
  const text = await page.locator("body").innerText();
  for (const s of [ANO, "PKG-2 Turma", NOME, "PKG-2 Estudante"]) expect(text, `gestor B exibiu "${s}"`).not.toContain(s);
});
