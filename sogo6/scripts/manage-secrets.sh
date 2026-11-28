#!/bin/bash
# =============================================================================
# SOGo 6 Secret Manager — generate, store, rotate secrets
#
# Usage:
#   ./manage-secrets.sh                  # create vault if missing, merge it into .env
#   ./manage-secrets.sh --list           # list all secrets (masked)
#   ./manage-secrets.sh --show           # show all secrets in plain text
#   ./manage-secrets.sh --rotate <key>   # rotate a single secret
#   ./manage-secrets.sh --rotate-all     # rotate every secret
#   ./manage-secrets.sh --env-file       # print docker-compose env_file content
#
# Vault file:  $VAULT_DIR/sogo6.vault.env  (gitignored, never commit)
# The stack reads .env only: the default run and every rotation merge the
# vault into $PROJECT_ROOT/.env (existing KEY= lines are replaced).
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
VAULT_DIR="$PROJECT_ROOT/secrets"
VAULT_FILE="$VAULT_DIR/sogo6.vault.env"
MARKER="# SOGo 6 Vault — auto-generated, do not edit manually"

# ── Key definitions ──────────────────────────────────────────────────────────
# Format: KEY_NAME|description|length
KEYS=(
  "SOGO_P_VOUCHER_SECRET|Voucher signing secret|32"
  "SOGO_AES_ENC_KEY|AES encryption key|32"
  "SOGO_P_DB_PASS|Database application password|24"
  "PG_PASSWORD|PostgreSQL password (PG_PASSWORD)|24"
  "MARIADB_ROOT_PASSWORD|MariaDB root password|24"
  "MARIADB_PASSWORD|MariaDB application password|24"
  "LDAP_ADMIN_PASSWORD|OpenLDAP admin password|24"
  "LDAP_CONFIG_PASSWORD|OpenLDAP config password|24"
  "SOGO_SECRET_KEY|Flask session / JWT fallback|64"
  "STALWART_SECRET|Stalwart mail recovery admin secret|24"
  "SOGO_P_ADMIN_PWD|SOGo admin password (admin UI)|16"
)

# Secrets that MUST equal another one (the server authenticates with them
# against the container the other one configures). Kept identical in the vault
# and rotated together: KEY=SOURCE_KEY
LINKED=(
  "SOGO_P_DB_PASS=MARIADB_PASSWORD"
  "SOGO_LDAP_BIND_PASSWORD=LDAP_ADMIN_PASSWORD"
)

# ── Helpers ──────────────────────────────────────────────────────────────────
random_secret() {
  local len="$1"
  if command -v openssl &>/dev/null; then
    openssl rand -hex "$((len / 2))" | cut -c1-"$len"
  else
    tr -dc 'a-zA-Z0-9' < /dev/urandom 2>/dev/null | head -c "$len" || true
  fi
}

sed_i() {
  # portable in-place sed (BSD sed needs an empty -i argument)
  if [[ "$OSTYPE" == "darwin"* ]]; then
    sed -i '' "$1" "$2"
  else
    sed -i "$1" "$2"
  fi
}

vault_value() {
  grep -m1 "^$1=" "$VAULT_FILE" | cut -d= -f2-
}

write_linked() {
  # keep every LINKED alias identical to its source (create + rotate paths)
  local entry alias_key src val
  for entry in "${LINKED[@]}"; do
    alias_key="${entry%%=*}"
    src="${entry#*=}"
    val="$(vault_value "$src")"
    if [ -z "$val" ]; then
      echo "WARN: $src missing from vault, cannot link $alias_key" >&2
      continue
    fi
    if grep -q "^${alias_key}=" "$VAULT_FILE"; then
      sed_i "s|^${alias_key}=.*|${alias_key}=${val}|" "$VAULT_FILE"
    else
      echo "${alias_key}=${val}" >> "$VAULT_FILE"
    fi
  done
}

sync_env() {
  # merge the vault into .env: replace existing KEY= lines, append missing keys
  local env_file="$PROJECT_ROOT/.env" key val
  if [ ! -f "$env_file" ]; then
    echo "No .env to update — 'cp .env.example .env' first, then run again."
    return 0
  fi
  while IFS='=' read -r key val; do
    case "$key" in
      ''|\#*) continue ;;
    esac
    if grep -q "^${key}=" "$env_file"; then
      sed_i "s|^${key}=.*|${key}=${val}|" "$env_file"
    else
      echo "${key}=${val}" >> "$env_file"
    fi
  done < "$VAULT_FILE"
  echo "Merged vault into $env_file"
}

init_vault() {
  mkdir -p "$VAULT_DIR"
  if [ ! -f "$VAULT_FILE" ]; then
    echo "$MARKER" > "$VAULT_FILE"
    echo "# Created: $(date -u +%Y-%m-%dT%H:%M:%SZ)" >> "$VAULT_FILE"
    echo "" >> "$VAULT_FILE"
    for entry in "${KEYS[@]}"; do
      key="${entry%%|*}"
      rest="${entry#*|}"
      len="${rest##*|}"
      echo "${key}=$(random_secret "$len")" >> "$VAULT_FILE"
    done
    write_linked
    echo "Vault created: $VAULT_FILE"
  else
    write_linked
    echo "Vault exists: $VAULT_FILE (use --rotate to change keys)"
  fi
  chmod 600 "$VAULT_FILE"
  sync_env
}

list_secrets() {
  if [ ! -f "$VAULT_FILE" ]; then
    echo "No vault file found. Run without flags to create one."
    exit 1
  fi
  echo "SOGo 6 Secrets (masked):"
  echo "------------------------"
  while IFS='=' read -r key val; do
    case "$key" in
      ''|\#*) continue ;;
    esac
    if [ ${#val} -gt 8 ]; then
      echo "  $key = ${val:0:4}...${val: -4} (${#val} chars)"
    else
      echo "  $key = (too short, ${#val} chars)"
    fi
  done < "$VAULT_FILE"
}

show_secrets() {
  if [ ! -f "$VAULT_FILE" ]; then
    echo "No vault file found."
    exit 1
  fi
  cat "$VAULT_FILE"
}

rotate_key() {
  local target_key="$1"
  if [ ! -f "$VAULT_FILE" ]; then
    echo "No vault file — run without flags first."
    exit 1
  fi
  local found=0
  for entry in "${KEYS[@]}"; do
    key="${entry%%|*}"
    if [ "$key" = "$target_key" ]; then
      found=1
      rest="${entry#*|}"
      len="${rest##*|}"
      new_val="$(random_secret "$len")"
      sed_i "s|^${key}=.*|${key}=${new_val}|" "$VAULT_FILE"
      write_linked
      echo "Rotated: $target_key (and the secrets linked to it)"
      echo "NOTE: a running stack keeps the old value in its database/LDAP —"
      echo "      change it there too (bash sogo6/scripts/reseed.sh) and recreate the container."
      sync_env
      break
    fi
  done
  if [ "$found" -eq 0 ]; then
    echo "Unknown key: $target_key"
    echo "Known keys:"
    for entry in "${KEYS[@]}"; do
      echo "  ${entry%%|*}"
    done
    exit 1
  fi
}

rotate_all() {
  for entry in "${KEYS[@]}"; do
    key="${entry%%|*}"
    rotate_key "$key"
  done
}

print_env_file() {
  if [ ! -f "$VAULT_FILE" ]; then
    echo "No vault file found."
    exit 1
  fi
  echo "# SOGo 6 secrets from $VAULT_FILE (already merged into .env by this script)"
  echo "# docker-compose reads .env; an env_file: entry is NOT needed."
  echo ""
  grep -v '^#' "$VAULT_FILE" | grep -v '^$'
}

# ── CLI ──────────────────────────────────────────────────────────────────────
case "${1:-}" in
  --list|-l)
    list_secrets
    ;;
  --show|-s)
    show_secrets
    ;;
  --rotate|-r)
    if [ -z "${2:-}" ]; then
      echo "Usage: $0 --rotate <KEY_NAME>"
      echo "Known keys:"
      for entry in "${KEYS[@]}"; do
        echo "  ${entry%%|*}"
      done
      exit 1
    fi
    rotate_key "$2"
    ;;
  --rotate-all|-R)
    rotate_all
    ;;
  --env-file|-e)
    print_env_file
    ;;
  --help|-h)
    sed -n '2,12p' "$0"
    exit 0
    ;;
  *)
    init_vault
    ;;
esac
