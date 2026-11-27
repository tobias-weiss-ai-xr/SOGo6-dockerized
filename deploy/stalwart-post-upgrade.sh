#!/usr/bin/env bash
# Idempotent registry repairs for sogo6-stalwart, applied via the JMAP API.
#
# Why this exists: Stalwart 0.16 keeps its whole server config in the registry
# (the data.db store), NOT in the mounted config*.toml — the stock 0.16.21 binary
# has no TOML parser, so a rebuilt/migrated store silently loses settings.
# Two failure modes seen on vhrz2392:
#
# A) 0.16.18 -> 0.16.21 migration drops/mangles the LDAP auth objects:
#   1. the Authentication singleton (default auth directory) is gone
#   2. the login Domain object (e.g. example.org) is gone  -> "Domain not found"
#   3. filterLogin placeholders {username} become literal "?"           -> bind never matches
# B) Imap.allowPlainTextAuth defaults to false: sogo6-server talks to Stalwart
#   over clear-text IMAP inside the compose network (sogo6-stalwart:143), so
#   every login fails with "NO LOGIN is disabled on the clear-text port."
#
# This script repairs all of the above. Safe to re-run.
# Requires: container running, STALWART_RECOVERY_ADMIN creds.
#
# Usage: [STALWART_DOMAIN=<real login domain>] STALWART_RECOVERY_ADMIN=... ./deploy/stalwart-post-upgrade.sh
# ⚠️ STALWART_DOMAIN must match the host's ACTUAL user domain (vhrz2392:
# example.org, contextual: sogo6.contextual-intelligence.org) — a wrong
# domain gets created in the registry and must be removed by hand.
set -euo pipefail

DOMAIN="${STALWART_DOMAIN:-example.org}"
ADMIN="${STALWART_RECOVERY_ADMIN:-admin:eval_admin_2026}"
CTR="${STALWART_CONTAINER:-sogo6-stalwart}"

jmap() { # JMAP request via the container's local HTTPS endpoint
  docker exec "$CTR" curl -sk -u "$ADMIN" -H 'Content-Type: application/json' \
    -d "$1" https://127.0.0.1:443/jmap
}

# 1. Default auth directory: point the Authentication singleton at the LDAP dir
DIR_ID=$(jmap "{\"using\":[\"urn:ietf:params:jmap:core\",\"urn:stalwart:jmap\"],\"methodCalls\":[[\"x:Directory/get\",{\"accountId\":\"0\",\"ids\":null},\"c1\"]]}" \
  | grep -o '"id":"[a-z0-9]*"' | head -1 | cut -d'"' -f4)
[ -n "$DIR_ID" ] || { echo "FATAL: no directory object in registry"; exit 1; }
echo "Directory: $DIR_ID"
jmap "{\"using\":[\"urn:ietf:params:jmap:core\",\"urn:stalwart:jmap\"],\"methodCalls\":[[\"x:Authentication/set\",{\"accountId\":\"0\",\"update\":{\"singleton\":{\"directoryId\":\"$DIR_ID\"}}},\"c1\"]]}" >/dev/null
echo "Authentication singleton -> $DIR_ID"

# 2. Login domain object (silently tolerated if it already exists)
jmap "{\"using\":[\"urn:ietf:params:jmap:core\",\"urn:stalwart:jmap\"],\"methodCalls\":[[\"x:Domain/set\",{\"accountId\":\"0\",\"create\":{\"d\":{\"name\":\"$DOMAIN\"}}},\"c1\"]]}" >/dev/null
echo "Domain ensured: $DOMAIN"

# 3. Repair the login filter placeholder if the migration mangled it
jmap "{\"using\":[\"urn:ietf:params:jmap:core\",\"urn:stalwart:jmap\"],\"methodCalls\":[[\"x:Directory/set\",{\"accountId\":\"0\",\"update\":{\"$DIR_ID\":{\"filterLogin\":\"(|(uid={username})(mail={username}))\"}}},\"c1\"]]}" >/dev/null
echo "filterLogin restored"

# 4. Clear-text IMAP auth: sogo6-server -> sogo6-stalwart:143 is unencrypted by
#    design (private compose network); with the default (false) IMAP answers
#    "NO LOGIN is disabled on the clear-text port." and SOGo mail is down.
IMAP_PLAIN=$(jmap "{\"using\":[\"urn:ietf:params:jmap:core\",\"urn:stalwart:jmap\"],\"methodCalls\":[[\"x:Imap/get\",{\"accountId\":\"0\",\"ids\":[\"singleton\"]},\"c1\"]]}" \
  | grep -o '"allowPlainTextAuth":[a-z]*' | head -1 | cut -d: -f2 || true)
if [ "$IMAP_PLAIN" != "true" ]; then
  jmap "{\"using\":[\"urn:ietf:params:jmap:core\",\"urn:stalwart:jmap\"],\"methodCalls\":[[\"x:Imap/set\",{\"accountId\":\"0\",\"update\":{\"singleton\":{\"allowPlainTextAuth\":true}}},\"c1\"]]}" >/dev/null
  echo "Imap.allowPlainTextAuth: ${IMAP_PLAIN:-unset} -> true"
else
  echo "Imap.allowPlainTextAuth already true"
fi

echo "Restarting $CTR ..."
docker restart "$CTR" >/dev/null
sleep 10
docker inspect "$CTR" --format 'Health: {{.State.Health.Status}}'
echo "Verify clear-text IMAP login from the compose network (expect: a OK ... Authentication successful):"
echo "  (printf 'a LOGIN testuser@%s password123\r\nb LOGOUT\r\n' \"$DOMAIN\") | docker exec -i sogo6-server bash -c 'exec 3<>/dev/tcp/sogo6-stalwart/143; cat <&3 & cat >&3; wait'"
echo "Verify IMAPS: (printf 'a LOGIN user@%s pw\r\nb LIST \"\" \"*\"\r\n' "$DOMAIN") | openssl s_client -connect 127.0.0.1:20993 -quiet" # IMAPS port per compose
