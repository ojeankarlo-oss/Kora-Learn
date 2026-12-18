// Extrai de src/lib/api.js (código de produção) o n-ésimo par from(<tabela>) + select(<literal>)
// do corpo de `export async function nome(`. Evita cópias que divergem do produto.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

const API = readFileSync(new URL("../../../../src/lib/api.js", import.meta.url), "utf8");

export function querySpec(fn, nth = 0) {
  const start = API.indexOf(`export async function ${fn}(`);
  assert.ok(start >= 0, `função ${fn} não encontrada em api.js`);
  const next = API.indexOf("\nexport ", start + 10);
  const body = API.slice(start, next < 0 ? undefined : next);
  const rx = /\.from\(\s*"([a-z_]+)"\s*\)\s*\.select\(\s*(?:"([^"]*)"|`([^`]*)`)/g;
  const all = [...body.matchAll(rx)];
  assert.ok(all[nth], `${fn}: select #${nth} não encontrado`);
  const select = (all[nth][2] ?? all[nth][3]).replace(/\s+/g, " ").trim();
  assert.ok(!select.includes("${"), `${fn}: select não literal`);
  return { table: all[nth][1], select };
}

export const runQuery = (client, fn, nth = 0) => {
  const q = querySpec(fn, nth);
  return client.from(q.table).select(q.select);
};
