#!/usr/bin/env bash
set +x
set -euo pipefail

# Long-lived R2 S3 pair. Reject malformed input without logging or normalizing it.
check_field() {
  local LC_ALL=C name=$1 expected=$2 value=${!1-} failed=0
  if [[ -z $value ]]; then
    echo "$name: missing" >&2
    return 1
  fi
  if (( ${#value} != expected )); then
    echo "$name: invalid length" >&2
    failed=1
  fi
  if [[ $value == *[!0-9a-fA-F]* ]]; then
    echo "$name: invalid characters" >&2
    failed=1
  fi
  return "$failed"
}

status=0
check_field R2_ACCESS_KEY_ID 32 || status=1
check_field R2_SECRET_ACCESS_KEY 64 || status=1
exit "$status"
