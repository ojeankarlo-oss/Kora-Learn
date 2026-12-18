#!/usr/bin/env node
// Verificador de embeds PostgREST ambíguos (Issue #15, PGRST201).
//
// O PostgREST recusa um embed quando há mais de uma FK entre as duas tabelas
// (ex.: FK original + FK composta por tenant da migration 040). Este verificador:
//   * lê as FKs REAIS do catálogo de um PostgreSQL descartável já migrado
//     (tests/school/sql/postgrest_fk_catalog.sql);
//   * encontra cada `.from("t").select(<literal>)` em src/ (aspas, crase, várias linhas);
//   * percorre os embeds aninhados (`alias:tabela!hint(...)`, `tabela(...)`), em
//     qualquer direção (muitos-para-um e um-para-muitos);
//   * acusa SOMENTE embed entre par com 2+ FKs sem hint, ou hint que não seja uma FK
//     existente ligando exatamente aquelas duas tabelas. Pares com FK única não são acusados.
// Uso: node scripts/check-postgrest-embeds.mjs --fks <arquivo> [arquivos ou diretórios...]
import { readFileSync, readdirSync, statSync } from "node:fs";
import { join, relative } from "node:path";

export function parseFks(text) {
  const fks = [];
  for (const raw of String(text).split("\n")) {
    const line = raw.trim();
    if (!line) continue;
    const [child, parent, name] = line.split("|");
    if (!child || !parent || !name) throw new Error(`linha de FK inválida: ${line}`);
    fks.push({ child, parent, name });
  }
  if (fks.length === 0) throw new Error("catálogo de FKs vazio (o banco foi migrado?)");
  return fks;
}

const pairKey = (a, b) => [a, b].sort().join("|");

export function buildIndex(fks) {
  const byPair = new Map();
  for (const fk of fks) {
    const k = pairKey(fk.child, fk.parent);
    if (!byPair.has(k)) byPair.set(k, []);
    byPair.get(k).push(fk);
  }
  return byPair;
}

function splitTop(sel) {
  const out = [];
  let depth = 0, cur = "";
  for (const ch of sel) {
    if (ch === "(") depth++;
    if (ch === ")") depth--;
    if (ch === "," && depth === 0) { out.push(cur); cur = ""; } else cur += ch;
  }
  if (cur.trim()) out.push(cur);
  return out.map((s) => s.trim()).filter(Boolean);
}

const JOIN_MODIFIERS = new Set(["inner", "left"]);

// `alias:tabela!hint!inner ( ... )` | `tabela(...)` | `...` com espaços/linhas.
function parseEmbed(item) {
  const m = item.match(/^(?:([a-z_][a-z0-9_]*)\s*:\s*)?([a-z_][a-z0-9_]*)((?:\s*![a-z_][a-z0-9_]*)*)\s*\(([\s\S]*)\)$/i);
  if (!m) return null;
  const marks = m[3].split("!").map((s) => s.trim()).filter(Boolean);
  const hints = marks.filter((h) => !JOIN_MODIFIERS.has(h.toLowerCase()));
  return { alias: m[1] ?? null, table: m[2], hints, inner: m[4] };
}

export function checkSelect(parent, select, index, where) {
  const findings = [];
  for (const item of splitTop(select)) {
    const e = parseEmbed(item);
    if (!e) continue;
    const rels = index.get(pairKey(parent, e.table)) ?? [];
    const label = `${where}: ${parent} -> ${e.alias ? `${e.alias}:` : ""}${e.table}`;
    if (e.hints.length > 1) {
      findings.push(`${label}: mais de um hint (${e.hints.join(", ")})`);
    } else if (e.hints.length === 1) {
      if (!rels.some((fk) => fk.name === e.hints[0])) {
        findings.push(`${label}: hint !${e.hints[0]} não é FK entre ${parent} e ${e.table}`);
      }
    } else if (rels.length > 1) {
      findings.push(`${label}: ambíguo (${rels.length} FKs: ${rels.map((f) => f.name).sort().join(", ")}); use !<fk>`);
    }
    findings.push(...checkSelect(e.table, e.inner, index, where));
  }
  return findings;
}

// Literais de select ligados a um .from("tabela") na mesma cadeia.
export function checkSource(source, index, file = "<src>") {
  const findings = [];
  const unanalyzed = [];
  const rx = /\.from\(\s*["']([a-z_][a-z0-9_]*)["']\s*\)\s*\.select\(\s*(?:"([^"]*)"|'([^']*)'|`([^`]*)`|([^)\s][^)]*))/g;
  let m;
  while ((m = rx.exec(source))) {
    const line = source.slice(0, m.index).split("\n").length;
    const literal = m[2] ?? m[3] ?? m[4];
    if (literal === undefined || literal.includes("${")) {
      unanalyzed.push(`${file}:${line}: select não literal (${(m[5] ?? literal).trim().slice(0, 40)})`);
      continue;
    }
    findings.push(...checkSelect(m[1], literal, index, `${file}:${line}`));
  }
  return { findings, unanalyzed };
}

function listFiles(paths) {
  const out = [];
  for (const p of paths) {
    const st = statSync(p);
    if (st.isDirectory()) {
      for (const n of readdirSync(p)) out.push(...listFiles([join(p, n)]));
    } else if (/\.(m?js|jsx|ts|tsx)$/.test(p)) out.push(p);
  }
  return out;
}

if (import.meta.url === `file://${process.argv[1]}`) {
  const args = process.argv.slice(2);
  const i = args.indexOf("--fks");
  if (i < 0 || !args[i + 1]) {
    console.error("uso: check-postgrest-embeds.mjs --fks <arquivo> [arquivos/diretórios]");
    process.exit(2);
  }
  const index = buildIndex(parseFks(readFileSync(args[i + 1], "utf8")));
  const targets = args.filter((_, k) => k !== i && k !== i + 1);
  const files = listFiles(targets.length ? targets : ["src"]);
  let findings = [], unanalyzed = [], embeds = 0;
  for (const f of files) {
    const src = readFileSync(f, "utf8");
    embeds += (src.match(/\.select\(/g) || []).length;
    const r = checkSource(src, index, relative(process.cwd(), f));
    findings.push(...r.findings);
    unanalyzed.push(...r.unanalyzed);
  }
  const ambiguousPairs = [...index.values()].filter((v) => v.length > 1).length;
  for (const u of unanalyzed) console.log(`INFO ${u}`);
  for (const f of findings) console.log(`FAIL ${f}`);
  console.log(`POSTGREST EMBEDS: ${findings.length ? "FAIL" : "PASS"} (${files.length} arquivos, ${embeds} selects, ${ambiguousPairs} pares com FKs múltiplas, ${findings.length} achados)`);
  process.exit(findings.length ? 1 : 0);
}
