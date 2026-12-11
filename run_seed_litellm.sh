#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

DEFAULT_ENDPOINT="https://brk-litellm.centralus.cloudapp.azure.com/v1"
DEFAULT_MODEL="claude-sonnet-5.5"
PASS_ENTRY="${LITELLM_PASS_ENTRY:-BRKT/LITELLM_API_KEY}"

export LITELLM_ENDPOINT="${LITELLM_ENDPOINT:-$DEFAULT_ENDPOINT}"

if [[ -z "${LITELLM_API_KEY:-}" ]]; then
  if ! command -v pass >/dev/null 2>&1; then
    echo "error: 'pass' CLI not found in PATH (needed to read $PASS_ENTRY)" >&2
    exit 1
  fi
  raw_key="$(pass show "$PASS_ENTRY")"
  LITELLM_API_KEY="${raw_key%%$'\n'*}"
  if [[ -z "$LITELLM_API_KEY" ]]; then
    echo "error: empty API key returned by 'pass show $PASS_ENTRY'" >&2
    exit 1
  fi
  export LITELLM_API_KEY
fi

exec "$SCRIPT_DIR/seed.py" -m "${SEED_MODEL:-$DEFAULT_MODEL}" "$@"
