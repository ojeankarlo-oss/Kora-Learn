#!/usr/bin/env bash
set -euo pipefail
set +x
umask 077
cd "$(dirname "$0")"
if [[ ${1:-} == backup || ${1:-} == check-r2 ]]; then
  bash ./r2-format.sh
  if [[ $1 == check-r2 ]]; then
    docker run --rm --network none --user postgres --cap-drop ALL --security-opt no-new-privileges \
      -e R2_ACCESS_KEY_ID -e R2_SECRET_ACCESS_KEY -v "$PWD:/scripts:ro" \
      --entrypoint bash postgres:17-bookworm@sha256:b05ed042e6779f57c6a9b67eb475035c254a7ac8b6dfb1280491aa5bd83da3b8 \
      /scripts/r2-format.sh
    echo 'R2 credential format OK on runner and in Docker'
    exit 0
  fi
fi
bin=$(mktemp -d)
trap 'rm -rf -- "$bin"' EXIT
chmod 755 "$bin"
curl -fsSL --retry 3 https://github.com/FiloSottile/age/releases/download/v1.3.1/age-v1.3.1-linux-amd64.tar.gz -o "$bin/a"
curl -fsSL --retry 3 https://downloads.rclone.org/v1.73.0/rclone-v1.73.0-linux-amd64.zip -o "$bin/r"
echo "bdc69c09cbdd6cf8b1f333d372a1f58247b3a33146406333e30c0f26e8f51377  $bin/a" | sha256sum -c -
echo "2a69bf23b6e937b03f4b6f71e97154543d81610b2e5d209e9a2b96b1f9c2d803  $bin/r" | sha256sum -c -
tar -xzf "$bin/a" -C "$bin" --strip-components=1 age/age age/age-keygen
unzip -p "$bin/r" '*/rclone' > "$bin/rclone"
chmod 755 "$bin"/{age,age-keygen,rclone}
opts=(--network none)
case ${1:-} in
  test) ;;
  backup)
    [[ ${BACKUP_ENABLED:-} == true ]] || exit 2
    opts=(-e BACKUP_DATABASE_URL -e R2_ACCESS_KEY_ID -e R2_SECRET_ACCESS_KEY -e BACKUP_AGE_RECIPIENT) ;;
  restore)
    opts+=(-v "${2:?absolute input directory}:/input:ro") ;;
  *) exit 2 ;;
esac
if [[ $1 != restore ]]; then
  ca="$bin/supabase-root.crt"
  curl --proto '=https' -fsS --retry 3 \
    https://supabase-downloads.s3-ap-southeast-1.amazonaws.com/prod/ssl/prod-ca-2021.crt -o "$ca"
  echo "700723581420dd1ac98fd7e9ac529f0ef210eadcaf87fc868a3ad7d114c2f3b7  $ca" | sha256sum -c -
  openssl verify -check_ss_sig -CAfile "$ca" "$ca"
  chmod 444 "$ca"
  # The pinned postgres image purges ca-certificates, so Go (rclone) finds no
  # system roots there. Hand rclone only the runner's Ubuntu-maintained bundle
  # (package ca-certificates), read-only; nothing is downloaded.
  roots="$bin/public-roots.pem"
  install -m 444 /etc/ssl/certs/ca-certificates.crt "$roots"
  grep -q -- '-----BEGIN CERTIFICATE-----' "$roots"
fi
docker run --rm --user postgres --cap-drop ALL --security-opt no-new-privileges \
  "${opts[@]}" -v "$bin:/tools:ro" -v "$PWD:/scripts:ro" \
  --entrypoint bash postgres:17-bookworm@sha256:b05ed042e6779f57c6a9b67eb475035c254a7ac8b6dfb1280491aa5bd83da3b8 \
  /scripts/inside.sh "$1"
if [[ $1 == test ]]; then
  # Credential-free TLS probe of the R2 endpoint (anonymous ListBuckets, no
  # bucket name, no keys). Proves the cause (no roots in the image) and the fix.
  for mode in image-only pinned; do
    docker run --rm --user postgres --cap-drop ALL --security-opt no-new-privileges \
      -v "$bin:/tools:ro" -v "$PWD:/scripts:ro" \
      --entrypoint bash postgres:17-bookworm@sha256:b05ed042e6779f57c6a9b67eb475035c254a7ac8b6dfb1280491aa5bd83da3b8 \
      /scripts/inside.sh tls-probe "$mode"
  done
fi
