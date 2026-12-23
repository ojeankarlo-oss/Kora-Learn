#!/usr/bin/env bash
set -euo pipefail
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
if [[ $1 == backup || $1 == test ]]; then
  export PGSSLROOTCERT=/tools/supabase-root.crt
  [[ -r $PGSSLROOTCERT && -s $PGSSLROOTCERT ]] || exit 2
fi
case "$1" in
  backup)
    valid_tls_uri "$BACKUP_DATABASE_URL" || exit 2
    [[ $BACKUP_AGE_RECIPIENT == age1* ]] || exit 2
    export RCLONE_CONFIG_R2_TYPE=s3 RCLONE_CONFIG_R2_PROVIDER=Cloudflare
    export RCLONE_CONFIG_R2_ENDPOINT=https://6d768952d6395646a4d45cc100632028.r2.cloudflarestorage.com
    export RCLONE_CONFIG_R2_REGION=auto RCLONE_CONFIG_R2_NO_CHECK_BUCKET=true
    export RCLONE_CONFIG_R2_ACCESS_KEY_ID="$R2_ACCESS_KEY_ID"
    export RCLONE_CONFIG_R2_SECRET_ACCESS_KEY="$R2_SECRET_ACCESS_KEY"
    [[ -n $R2_ACCESS_KEY_ID && -n $R2_SECRET_ACCESS_KEY ]]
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
  *) exit 2 ;;
esac
