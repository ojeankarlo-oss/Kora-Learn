// STAGING-SC004-01 — jornadas de INTERFACE do SC-004 no app real (vite preview) contra o
// stack Supabase descartável. Sessões reais (GoTrue). Roda depois de tests/sc004 (API).
// O que a tela mostra não prova autorização: o controle é provado na suíte de API e no QA SQL.
// Aqui se prova que a interface usa o backend correto e comunica o resultado com honestidade.
import { test, expect } from "@playwright/test";
import { readFileSync } from "node:fs";

const M = JSON.parse(readFileSync(new URL("../../fixtures/fixture-manifest.json", import.meta.url), "utf8"));
const PASSWORD = process.env.KORA_STG_FIXTURE_PASSWORD;
const PROF_A1 = M.users.profA1.nome;
const TURMA_A1 = M.turmas.A1.nome;
const MAT_A = M.disciplinas.A.nome;
const OPCAO_A1_MAT = `${TURMA_A1} — ${MAT_A}`;
const NOMES_B = [M.tenants.B.nome, M.users.gestorB.nome, M.users.profB1.nome, M.users.alunoB1.nome, M.turmas.B1.nome, M.disciplinas.B.nome];
const NOMES_A = [M.tenants.A.nome, PROF_A1, M.users.profA2.nome, M.users.alunoA1.nome, TURMA_A1, M.turmas.A2.nome];

// Ordem do arquivo preservada (1 worker), mas sem modo serial: uma falha não impede que as
// demais jornadas rodem e reportem o próprio resultado (run 50407305101: 8 "did not run").
test.describe.configure({ mode: "default" });
test.skip(!PASSWORD, "KORA_STG_FIXTURE_PASSWORD ausente (NOT RUN)");

async function login(page, alias) {
  await page.goto("./");
  await expect(page.getByText("Entrar na plataforma")).toBeVisible();
  await page.getByPlaceholder("voce@exemplo.com").first().fill(M.users[alias].email);
  await page.getByPlaceholder("••••••••").fill(PASSWORD);
  await page.getByRole("button", { name: "Entrar", exact: true }).click();
  await expect(page.getByText("Entrar na plataforma")).toBeHidden({ timeout: 20_000 });
}

async function expectNoneOf(page, nomes, quem) {
  await page.waitForLoadState("networkidle");
  const text = await page.locator("body").innerText();
  for (const s of nomes) expect(text, `${quem} exibiu "${s}"`).not.toContain(s);
}

// Painel de atribuições = pai direto do título (VinculosProfessorTurma: <div box><div título/>…).
// run 50407305101: o filtro por ancestrais resolvia um <div> sem os 3 <select>.
const painelAtribuicoes = (page) => page.getByText("Atribuição professor ↔ turma ↔ disciplina", { exact: true }).locator("xpath=..");

async function abrirAtribuicoes(page) {
  await page.getByRole("button", { name: "Configurações", exact: true }).click();
  await expect(page.getByText("Atribuição professor ↔ turma ↔ disciplina")).toBeVisible({ timeout: 20_000 });
  await expect(page.getByText("Carregando atribuições...")).toHaveCount(0, { timeout: 20_000 });
}

// Select da Chamada = irmão do rótulo "Turma" (no GestorApp o 1º <select> da página é o
// filtro "Unidade"; run 50410061846).
const selectChamada = (page) => page.getByText("Turma", { exact: true }).locator("xpath=following-sibling::select[1]");

async function selecionarPorPrefixo(select, prefixo) {
  const valor = await select.locator("option").evaluateAll((opts, p) =>
    (opts.find((o) => o.textContent.trim().startsWith(p)) || {}).value, prefixo);
  expect(valor, `opção iniciando por "${prefixo}"`).toBeTruthy();
  await select.selectOption(valor);
}

test("UI-01 gestor A cria atribuição professor–turma–disciplina pela tela", async ({ page }) => {
  await login(page, "gestorA");
  await expect(page.getByText("Gestor · Gestor")).toBeVisible({ timeout: 20_000 });
  await abrirAtribuicoes(page);
  const painel = painelAtribuicoes(page);
  const selects = painel.locator("select");
  await expect(selects).toHaveCount(3);
  await expect(painel.getByRole("button", { name: "Atribuir" })).toBeDisabled();
  await selects.nth(0).selectOption({ label: PROF_A1 });
  await selects.nth(1).selectOption({ label: TURMA_A1 });
  await expect(selects.nth(2).locator("option", { hasText: MAT_A })).toHaveCount(1, { timeout: 15_000 });
  await expect(selects.nth(2).locator("option", { hasText: M.disciplinas.B.nome })).toHaveCount(0);
  await selects.nth(2).selectOption({ label: MAT_A });
  await painel.getByRole("button", { name: "Atribuir" }).click();
  await expect(page.getByText("Atribuição criada ✓")).toBeVisible({ timeout: 15_000 });
  await expect(painel.locator("div").filter({ hasText: PROF_A1 }).filter({ hasText: `${TURMA_A1} / ${MAT_A}` }).last()).toBeVisible();
  await expectNoneOf(page, NOMES_B, "gestor A");
});

test("UI-02 professor A1 vê a atribuição e a Agenda fica oculta", async ({ page }) => {
  await login(page, "profA1");
  const cartao = page.getByRole("button").filter({ hasText: TURMA_A1 }).filter({ hasText: MAT_A });
  await expect(cartao).toHaveCount(1, { timeout: 20_000 });
  await cartao.click();
  await expect(page.getByRole("button", { name: "Materiais" })).toBeVisible();
  await expect(page.getByRole("button", { name: "Chamada" })).toBeVisible();
  await expect(page.getByRole("button", { name: "Agenda" })).toHaveCount(0);
  await expectNoneOf(page, NOMES_B, "professor A1");
});

test("UI-03/04 professor abre a Chamada, vê os alunos autorizados e recebe confirmação real", async ({ page }) => {
  await login(page, "profA1");
  await page.getByRole("button").filter({ hasText: TURMA_A1 }).filter({ hasText: MAT_A }).click();
  await page.getByRole("button", { name: "Chamada" }).click();
  await selectChamada(page).selectOption({ label: OPCAO_A1_MAT });
  const resposta = page.waitForResponse((r) => r.url().includes("/rest/v1/rpc/teacher_assignment_roster"));
  await page.getByRole("button", { name: /Iniciar chamada/ }).click();
  expect((await resposta).status(), "roster pela RPC canônica").toBe(200);
  await expect(page.getByText(M.users.alunoA1.nome)).toBeVisible({ timeout: 15_000 });
  await expect(page.getByText(M.users.alunoA1b.nome)).toBeVisible();
  await expect(page.getByText(M.users.alunoA2.nome)).toHaveCount(0);
  await expect(page.getByText(M.users.alunoB1.nome)).toHaveCount(0);
  const gravacao = page.waitForResponse((r) => r.url().includes("/rest/v1/presencas") && r.request().method() === "POST");
  await page.getByRole("button", { name: "Salvar chamada" }).click();
  expect((await gravacao).ok(), "presenças gravadas pelo backend").toBeTruthy();
  await expect(page.getByText("Chamada salva ✓ (2 alunos)")).toBeVisible({ timeout: 15_000 });
});

test("UI-05 professor publica material na turma/disciplina atribuída", async ({ page }) => {
  await login(page, "profA1");
  await page.getByRole("button").filter({ hasText: TURMA_A1 }).filter({ hasText: MAT_A }).click();
  await page.getByRole("button", { name: "Materiais" }).click();
  const titulo = `STG UI material ${Date.now()}`;
  await page.getByPlaceholder("Ex.: Capítulo 3 — Frações").fill(titulo);
  const envio = page.waitForResponse((r) => r.url().includes("/rest/v1/materiais_professor") && r.request().method() === "POST");
  await page.getByRole("button", { name: "Publicar material" }).click();
  expect((await envio).ok(), "material gravado").toBeTruthy();
  await expect(page.getByText(titulo)).toBeVisible({ timeout: 15_000 });
});

test("UI-10a falha de rede na roster gera mensagem de conexão, sem chamada iniciada", async ({ page }) => {
  await login(page, "profA1");
  await page.getByRole("button").filter({ hasText: TURMA_A1 }).filter({ hasText: MAT_A }).click();
  await page.getByRole("button", { name: "Chamada" }).click();
  await selectChamada(page).selectOption({ label: OPCAO_A1_MAT });
  await page.route("**/rest/v1/rpc/teacher_assignment_roster**", (route) => route.abort("internetdisconnected"));
  await page.getByRole("button", { name: /Iniciar chamada/ }).click();
  await expect(page.getByText("Falha de conexão. Verifique a internet e tente novamente.")).toBeVisible({ timeout: 15_000 });
  await expect(page.getByRole("button", { name: "Salvar chamada" })).toHaveCount(0);
  await page.unroute("**/rest/v1/rpc/teacher_assignment_roster**");
});

test("UI-10b turma sem alunos: mensagem adequada e nenhuma aula criada", async ({ page }) => {
  await login(page, "profA2");
  await page.getByRole("button").filter({ hasText: M.sc004.turmas.A3.nome }).click();
  await page.getByRole("button", { name: "Chamada" }).click();
  await selectChamada(page).selectOption({ label: `${M.sc004.turmas.A3.nome} — ${MAT_A}` });
  let criouAula = false;
  page.on("request", (r) => { if (r.url().includes("/rest/v1/registros_aula") && r.method() === "POST") criouAula = true; });
  await page.getByRole("button", { name: /Iniciar chamada/ }).click();
  await expect(page.getByText("Nenhum aluno com matrícula ativa nesta turma. A chamada não foi iniciada.")).toBeVisible({ timeout: 15_000 });
  expect(criouAula, "nenhum registro de aula para turma sem alunos").toBe(false);
});

test("UI-08 Escola B não vê dados da Escola A (professor e gestor)", async ({ page }) => {
  await login(page, "profB1");
  await expect(page.getByRole("button").filter({ hasText: M.turmas.B1.nome })).toHaveCount(1, { timeout: 20_000 });
  await expectNoneOf(page, NOMES_A, "professor B1");
  await page.evaluate(() => { for (const k of Object.keys(localStorage)) if (k.startsWith("sb-")) localStorage.removeItem(k); });
  await login(page, "gestorB");
  await abrirAtribuicoes(page);
  await expectNoneOf(page, NOMES_A, "gestor B (atribuições)");
});

test("UI-09 gestor usa a Chamada (limitação: 1ª disciplina do curso)", async ({ page }) => {
  await login(page, "gestorA");
  await page.getByRole("button", { name: "Chamada", exact: true }).click();
  const select = selectChamada(page);
  // PILOT-READINESS-01 (run 50440884364): esperar as opções carregarem antes de selecionar;
  // sem isso a negativa de B1 podia passar vazia e a seleção corria contra a carga.
  await expect(select.locator("option", { hasText: TURMA_A1 }).first()).toBeAttached({ timeout: 20_000 });
  await expect(select.locator("option", { hasText: M.turmas.B1.nome })).toHaveCount(0);
  await selecionarPorPrefixo(select, TURMA_A1);
  await page.getByRole("button", { name: /Iniciar chamada/ }).click();
  await expect(page.getByText(M.users.alunoA1.nome)).toBeVisible({ timeout: 15_000 });
  await page.getByRole("button", { name: "Salvar chamada" }).click();
  await expect(page.getByText("Chamada salva ✓ (2 alunos)")).toBeVisible({ timeout: 15_000 });
});

test("UI-06 gestor revoga e o professor perde o acesso", async ({ page }) => {
  await login(page, "gestorA");
  await abrirAtribuicoes(page);
  const painel = painelAtribuicoes(page);
  const linha = painel.locator("div").filter({ hasText: `${TURMA_A1} / ${MAT_A}` }).filter({ hasText: PROF_A1 })
    .filter({ has: page.getByRole("button", { name: "Revogar" }) }).last();
  page.once("dialog", (d) => d.accept());
  await linha.getByRole("button", { name: "Revogar" }).click();
  await expect(page.getByText("Atribuição revogada")).toBeVisible({ timeout: 15_000 });
  await expect(painel.getByText(`${TURMA_A1} / ${MAT_A}`)).toHaveCount(0);
  await page.evaluate(() => { for (const k of Object.keys(localStorage)) if (k.startsWith("sb-")) localStorage.removeItem(k); });
  await login(page, "profA1");
  await expect(page.getByText("Nenhuma turma atribuída a você ainda", { exact: false })).toBeVisible({ timeout: 20_000 });
  await expect(page.getByRole("button").filter({ hasText: TURMA_A1 })).toHaveCount(0);
});
