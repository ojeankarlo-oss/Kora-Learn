#!/usr/bin/env bash
set -euo pipefail
set +x
umask 077
export PATH="/tools:$PATH"
work=$(mktemp -d)
cd "$work"
trap 'rm -rf -- "$work"' EXIT
export HOME=$work RCLONE_CONFIG=/dev/null
cluster() {
  export PGHOST=$work PGDATABASE=postgres
  initdb -D "$1" -A trust >/dev/null
  pg_ctl -D "$1" -o "-k $work -h ''" -l "$work/server.log" -w start >/dev/null
}
dump() {
  pg_dump -d "${BACKUP_DATABASE_URL:-postgres}" -w --schema=public --no-owner --no-privileges -f dump.sql 2>/dev/null || return 1
  # Only default pg_dump COPY blocks with at least one row qualify.
  awk '/^COPY .* FROM stdin;$/ {copying=1; next}
       /^\\\.$/ {copying=0; next}
       copying {found=1} END {exit !found}' dump.sql || return 3
  age -r "$BACKUP_AGE_RECIPIENT" -o backup.age dump.sql || return 1
  rm dump.sql || return 1
  sha256sum backup.age > backup.sha256
}
transfer() {
  for file in backup.age backup.sha256; do
    rclone copyto "$file" "$1/$file"
    rclone cat "$1/$file" | cmp - "$file"
  done
}
restore() {
  (cd "$1" && sha256sum backup.age | cmp - backup.sha256) || return 4
  age -d -i "$1/identity" -o restored.sql "$1/backup.age" || return 5
  cluster target
  # pg_dump --schema=public includes CREATE SCHEMA public.
  psql -Xq -v ON_ERROR_STOP=1 -c "DROP SCHEMA public"
  if [[ $1 == mock ]]; then
    psql -Xq -v ON_ERROR_STOP=1 -1 -f restored.sql >/dev/null
  else
    psql -Xq -v ON_ERROR_STOP=1 -1 -f restored.sql >/dev/null 2>&1
  fi
}
# Reject extra libpq parameters that could override the pinned root or hostname.
valid_tls_uri() {
  [[ $1 =~ ^postgresql://[^@/?]+@aws-0-sa-east-1[.]pooler[.]supabase[.]com:5432/postgres[?]sslmode=verify-full$ ]]
}
r2_remote() {
  export RCLONE_CONFIG_R2_TYPE=s3 RCLONE_CONFIG_R2_PROVIDER=Cloudflare
  export RCLONE_CONFIG_R2_ENDPOINT=https://6d768952d6395646a4d45cc100632028.r2.cloudflarestorage.com
  export RCLONE_CONFIG_R2_REGION=auto RCLONE_CONFIG_R2_NO_CHECK_BUCKET=true
}
if [[ $1 == backup || $1 == test ]]; then
  export PGSSLROOTCERT=/tools/supabase-root.crt
  [[ -r $PGSSLROOTCERT && -s $PGSSLROOTCERT ]] || exit 2
  # rclone only (--ca-cert); libpq keeps the pinned Supabase root above.
  export RCLONE_CA_CERT=/tools/public-roots.pem
  [[ -r $RCLONE_CA_CERT && -s $RCLONE_CA_CERT ]] || exit 2
fi
case "$1" in
  backup)
    valid_tls_uri "$BACKUP_DATABASE_URL" || exit 2
    [[ $BACKUP_AGE_RECIPIENT == age1* ]] || exit 2
    r2_remote
    export RCLONE_CONFIG_R2_ACCESS_KEY_ID="$R2_ACCESS_KEY_ID"
    export RCLONE_CONFIG_R2_SECRET_ACCESS_KEY="$R2_SECRET_ACCESS_KEY"
    R2_ACCESS_KEY_ID="$RCLONE_CONFIG_R2_ACCESS_KEY_ID" \
      R2_SECRET_ACCESS_KEY="$RCLONE_CONFIG_R2_SECRET_ACCESS_KEY" bash /scripts/r2-format.sh
    dump
    unset BACKUP_DATABASE_URL
    transfer "r2:kora-learn-backups/homologation/postgres/$(date -u +%Y%m%dT%H%M%SZ)-$(cat /proc/sys/kernel/random/uuid)"
    echo 'Upload and readback OK' ;;
  restore) restore /input; echo 'Disposable restore OK' ;;
  test)
    uri='postgresql://synthetic@aws-0-sa-east-1.pooler.supabase.com:5432/postgres'
    valid_tls_uri "$uri?sslmode=verify-full"
    for bad in "$uri?sslmode=require" "$uri?sslrootcert=system&sslmode=verify-full" "$uri?sslmode=verify-full&host=other" "postgresql://synthetic@other:5432/postgres?sslmode=verify-full"; do
      if valid_tls_uri "$bad"; then exit 1; fi
    done
    echo 'Pinned CA readable and strict TLS URI checks OK'
    # Synthetic credentials only. Verify diagnostics never echo the input.
    export R2_ACCESS_KEY_ID R2_SECRET_ACCESS_KEY
    printf -v R2_ACCESS_KEY_ID '%032d' 1
    printf -v R2_SECRET_ACCESS_KEY '%064d' 2
    bash /scripts/r2-format.sh
    reject() {
      local output
      if output=$(bash /scripts/r2-format.sh 2>&1); then exit 1; fi
      [[ $output == "$1" ]] || exit 1
    }
    R2_ACCESS_KEY_ID='' reject 'R2_ACCESS_KEY_ID: missing'
    R2_ACCESS_KEY_ID=abc reject 'R2_ACCESS_KEY_ID: invalid length'
    R2_ACCESS_KEY_ID="${R2_ACCESS_KEY_ID:1}"$'\n' reject 'R2_ACCESS_KEY_ID: invalid characters'
    R2_SECRET_ACCESS_KEY="${R2_SECRET_ACCESS_KEY:1} " reject 'R2_SECRET_ACCESS_KEY: invalid characters'
    R2_SECRET_ACCESS_KEY="$R2_SECRET_ACCESS_KEY"$'\r\n' reject $'R2_SECRET_ACCESS_KEY: invalid length\nR2_SECRET_ACCESS_KEY: invalid characters'
    unset R2_ACCESS_KEY_ID R2_SECRET_ACCESS_KEY
    echo 'R2 format and redaction checks OK'
    cluster source
    age-keygen -o identity 2>/dev/null
    BACKUP_AGE_RECIPIENT=$(age-keygen -y identity)
    psql -Xq -c 'CREATE TABLE sample(tenant int PRIMARY KEY, value text NOT NULL)'
    rc=0
    dump || rc=$?
    [[ $rc == 3 ]]
    echo 'Empty table rejected'
    psql -Xq -c "INSERT INTO sample VALUES (1,'one'),(2,'two')"
    dump
    transfer "$work/mock"
    echo 'Encrypted local transfer and readback OK'
    pg_ctl -D source -w stop >/dev/null
    cp identity mock/
    printf x >> mock/backup.age
    rc=0
    restore mock || rc=$?
    [[ $rc == 4 ]]
    echo 'Tampering rejected'
    cp backup.age mock/
    restore mock
    [[ $(psql -XAtc "SELECT string_agg(tenant || value, ',' ORDER BY tenant) FROM sample") == 1one,2two ]]
    echo 'Disposable restore and two synthetic rows OK' ;;
  tls-probe)
    # No secrets in this mode; the container env has none of them.
    [[ -z ${SSL_CERT_FILE:-}${SSL_CERT_DIR:-}${R2_ACCESS_KEY_ID:-}${R2_SECRET_ACCESS_KEY:-} ]] || exit 2
    [[ ! -e /etc/ssl/certs/ca-certificates.crt ]] || exit 1
    echo 'Image has no system CA bundle'
    r2_remote
    export RCLONE_CONFIG_R2_ENV_AUTH=false
    case ${2:-} in
      image-only) ;;
      pinned)
        export RCLONE_CA_CERT=/tools/public-roots.pem
        [[ -r $RCLONE_CA_CERT && -s $RCLONE_CA_CERT ]] || exit 2 ;;
      *) exit 2 ;;
    esac
    rc=0
    out=$(rclone lsd r2: --retries 1 --low-level-retries 1 --contimeout 15s --timeout 30s 2>&1) || rc=$?
    # Anonymous access must still be refused by R2.
    (( rc != 0 )) || exit 1
    if [[ $2 == image-only ]]; then
      grep -q 'x509: certificate signed by unknown authority' <<<"$out" || { echo "$out" >&2; exit 1; }
      echo 'Without roots: x509 unknown authority reproduced'
    else
      if grep -q 'x509' <<<"$out" || ! grep -Eq 'StatusCode: 4[0-9][0-9]|status code: 4[0-9][0-9]|AccessDenied|Unauthorized|SignatureDoesNotMatch' <<<"$out"; then
        echo "$out" >&2; exit 1
      fi
      echo 'With runner roots: certificate verified, anonymous request refused by R2'
    fi ;;
  *) exit 2 ;;
esac
