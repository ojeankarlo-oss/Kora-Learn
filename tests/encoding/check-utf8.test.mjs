// Testes do verificador scripts/check-utf8.mjs.
// Cada caso roda o script real dentro de um repositório Git descartável,
// criado em um diretório temporário, sem tocar na árvore principal.
//
// Os escapes Unicode usados nos casos são montados por concatenação
// (BARRA + "u00e9") para que este arquivo continue aprovado por check:encoding.

import { test } from "node:test";
import assert from "node:assert/strict";
import { execFileSync, spawnSync } from "node:child_process";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const raizDoProjeto = resolve(dirname(fileURLToPath(import.meta.url)), "..", "..");
const script = join(raizDoProjeto, "scripts", "check-utf8.mjs");

const BARRA = "\\";
const escape = (hex) => `${BARRA}u${hex}`;

// Bytes que não formam UTF-8 válido (0xC3 sem continuação, 0xFF isolado).
const BYTES_INVALIDOS = Buffer.from([0x61, 0xc3, 0x28, 0xff, 0x62]);

function criarRepositorio(arquivos) {
  const dir = mkdtempSync(join(tmpdir(), "kora-check-utf8-"));
  execFileSync("git", ["init", "-q"], { cwd: dir });
  for (const [caminho, conteudo] of Object.entries(arquivos)) {
    const destino = join(dir, caminho);
    mkdirSync(dirname(destino), { recursive: true });
    writeFileSync(destino, conteudo);
  }
  if (Object.keys(arquivos).length > 0) {
    execFileSync("git", ["add", "-A"], { cwd: dir });
  }
  return dir;
}

function executarVerificador(dir) {
  const resultado = spawnSync(process.execPath, [script], { cwd: dir, encoding: "utf8" });
  return { status: resultado.status, stdout: resultado.stdout, stderr: resultado.stderr };
}

function verificar(arquivos, depois) {
  const dir = criarRepositorio(arquivos);
  try {
    depois?.(dir);
    return executarVerificador(dir);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

test("aprova arquivos de texto UTF-8 válidos com acentos reais", () => {
  const r = verificar({
    "src/app.js": 'export const titulo = "Educação é ação";\n',
    "docs/leia.md": "# Configuração\n\nInformações em português.\n",
    "dados.json": '{ "nome": "São Paulo" }\n',
  });
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stdout, /UTF-8 válido: 3 arquivos de texto verificados\./);
  assert.equal(r.stderr, "");
});

test("aprova repositório sem arquivos rastreados", () => {
  const r = verificar({});
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stdout, /UTF-8 válido: 0 arquivos de texto verificados\./);
});

test("reprova arquivo de texto com bytes UTF-8 inválidos", () => {
  const r = verificar({
    "src/ok.js": "export const ok = true;\n",
    "src/quebrado.js": BYTES_INVALIDOS,
  });
  assert.equal(r.status, 1);
  assert.match(r.stderr, /src\/quebrado\.js: não está codificado como UTF-8 válido\./);
  assert.doesNotMatch(r.stderr, /src\/ok\.js/);
});

test("reprova Latin-1 (ISO-8859-1) com acento", () => {
  const r = verificar({ "docs/latin1.md": Buffer.from("Educa\xe7\xe3o\n", "latin1") });
  assert.equal(r.status, 1);
  assert.match(r.stderr, /docs\/latin1\.md: não está codificado como UTF-8 válido\./);
});

test("lista todas as falhas, uma por arquivo", () => {
  const r = verificar({
    "a.js": BYTES_INVALIDOS,
    "b.ts": `const x = "${escape("00e9")}";\n`,
  });
  assert.equal(r.status, 1);
  const linhas = r.stderr.trim().split("\n");
  assert.equal(linhas.length, 2);
  assert.match(r.stderr, /a\.js: não está codificado como UTF-8 válido\./);
  assert.match(r.stderr, /b\.ts: contém escape Unicode; use caracteres UTF-8 reais\./);
});

test("reprova escape Unicode no lugar de caractere real", () => {
  const r = verificar({ "src/texto.jsx": `const t = "Educa${escape("00e7")}${escape("00e3")}o";\n` });
  assert.equal(r.status, 1);
  assert.match(r.stderr, /src\/texto\.jsx: contém escape Unicode; use caracteres UTF-8 reais\./);
});

test("escape Unicode é detectado sem diferenciar maiúsculas no hexadecimal", () => {
  const r = verificar({ "x.md": `texto ${escape("00E9")}\n` });
  assert.equal(r.status, 1);
  assert.match(r.stderr, /x\.md: contém escape Unicode/);
});

test("permite intervalo de escapes em regex de normalização", () => {
  const r = verificar({
    "src/normalizar.js": `export const n = (s) => s.normalize("NFD").replace(/[${escape("0300")}-${escape("036f")}]/g, "");\n`,
  });
  assert.equal(r.status, 0, r.stderr);
});

test("reprova quando há intervalo permitido e também escape isolado", () => {
  const r = verificar({
    "src/misto.js": `const a = /[${escape("0300")}-${escape("036f")}]/; const b = "${escape("00e9")}";\n`,
  });
  assert.equal(r.status, 1);
  assert.match(r.stderr, /src\/misto\.js: contém escape Unicode/);
});

test("não confunde sequência sem 4 dígitos hexadecimais com escape", () => {
  const r = verificar({ "src/caminho.js": `const p = "C:${BARRA}${BARRA}users${BARRA}${BARRA}ana";\n` });
  assert.equal(r.status, 0, r.stderr);
});

test("ignora arquivos binários mesmo com bytes inválidos", () => {
  const r = verificar({
    "public/logo.png": BYTES_INVALIDOS,
    "public/fonte.woff2": BYTES_INVALIDOS,
    "docs/manual.PDF": BYTES_INVALIDOS,
    "src/ok.js": "export {};\n",
  });
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stdout, /UTF-8 válido: 1 arquivos de texto verificados\./);
});

test("ignora extensões fora da lista de texto", () => {
  const r = verificar({
    "scripts/deploy.sh": BYTES_INVALIDOS,
    "Makefile": BYTES_INVALIDOS,
    "src/ok.js": "export {};\n",
  });
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stdout, /UTF-8 válido: 1 arquivos de texto verificados\./);
});

test("reconhece extensões de texto sem diferenciar maiúsculas", () => {
  const r = verificar({ "docs/LEIA.MD": BYTES_INVALIDOS });
  assert.equal(r.status, 1);
  assert.match(r.stderr, /docs\/LEIA\.MD: não está codificado como UTF-8 válido\./);
});

test("verifica apenas arquivos rastreados pelo Git", () => {
  const r = verificar({ "src/ok.js": "export {};\n" }, (dir) => {
    writeFileSync(join(dir, "nao-rastreado.js"), BYTES_INVALIDOS);
  });
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stdout, /UTF-8 válido: 1 arquivos de texto verificados\./);
});

test("o próprio scripts/check-utf8.mjs é pulado, mas contado", () => {
  const r = verificar({ "scripts/check-utf8.mjs": `const x = "${escape("00e9")}";\n` });
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stdout, /UTF-8 válido: 1 arquivos de texto verificados\./);
});
