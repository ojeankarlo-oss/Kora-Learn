#!/usr/bin/env bash
# Deriva provision.sh para a configuração de Auth do piloto: cadastro público OFF e
# confirmação de e-mail ON, com Edge Function e caixa de e-mail LOCAL (mailpit).
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(git -C "$DIR" rev-parse --show-toplevel)"
export KORA_STG_WORKDIR="${RUNNER_TEMP:?}/kora-stg" KORA_STG_REPO_ROOT="$ROOT"
export KORA_STG_EXCLUDE="realtime,studio,imgproxy,logflare,vector,supavisor,postgres-meta"
W="$KORA_STG_WORKDIR"; mkdir -p "$W"
npx --yes "supabase@${KORA_STG_SUPABASE_CLI_VERSION}" init --workdir "$W" >/dev/null
mkdir -p "$W/supabase/functions" "$W/src/lib"
cp -r "$ROOT/supabase/functions/ativar-convite" "$W/supabase/functions/"
cp "$ROOT/src/lib/ativarConvite.js" "$W/src/lib/"
printf '\n[functions.ativar-convite]\nverify_jwt = false\n' >> "$W/supabase/config.toml"
sed -i '/^\[auth\]$/,/^\[/ s/^enable_signup = .*/enable_signup = false/' "$W/supabase/config.toml"
sed -i -E 's#^site_url = .*#site_url = "http://127.0.0.1:4173/Kora-Learn/"#; s/^(email_sent) = .*/\1 = 1000/' "$W/supabase/config.toml"
sed 's/(enable_confirmations) = \.\*\/\\1 = false/(enable_confirmations) = .*\/\\1 = true/' "$DIR/provision.sh" > "$DIR/.provision-rh.sh"
grep -q '1 = true' "$DIR/.provision-rh.sh" || { echo "ABORT: confirmação não foi ligada"; exit 1; }
bash "$DIR/.provision-rh.sh"
grep -nE '^(enable_signup|enable_confirmations|site_url)' "$W/supabase/config.toml"
