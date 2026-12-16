#!/usr/bin/env bash
# Idempotent registry bootstrap + repair for sogo6-stalwart, applied via the JMAP API.
#
# Why this exists: Stalwart (0.16 stock AND the 1.2.x stalwart-rewrite fork) keeps
# its whole server config in the registry (the SQLite store pointed to by
# /etc/stalwart/config.json) — NOT in the mounted config*.toml. Neither binary
# has a TOML parser, so a rebuilt/migrated/new store silently loses every setting.
# Failure modes seen on vhrz2392:
#
# A) 0.16.18 -> 0.16.21 migration drops/mangles the LDAP auth objects:
#   1. the Authentication singleton (default auth directory) is gone
#   2. the login Domain object (e.g. example.org) is gone  -> "Domain not found"
#   3. filterLogin placeholders {username} become literal "?"           -> bind never matches
# B) A fresh store (new image line, e.g. the 1.2.x fork on a new database) has
#   no LDAP directory at all, and 1.2.x's safe defaults open only
#   25/465/993/995/4190/443/8080 — no clear-text IMAP 143 (587 was never open).
# C) Imap.allowPlainTextAuth defaults to false: sogo6-server talks to Stalwart
#   over clear-text IMAP inside the compose network (sogo6-stalwart:143), so
#   every login fails with "NO LOGIN is disabled on the clear-text port."
# D) The default tracer logs to /var/log/stalwart/ which does not exist in the
#    container -> no logs at all. Switched to stdout (docker logs).
#
# This script makes all of the above converge. Every step is create-or-repair and
# safe to re-run. The LDAP bind secret is referenced as an environment variable
# (LDAP_ADMIN_PASSWORD, set by docker-compose) so no secret lands in the registry.
# Requires: container running, python3 + docker CLI on the host, STALWART_RECOVERY_ADMIN.
#
# Usage: [STALWART_DOMAIN=example.org] [LDAP_URL=…] [LDAP_BASE_DN=…] [LDAP_BIND_DN=…]
#        STALWART_RECOVERY_ADMIN=admin:<pw> ./deploy/stalwart-post-upgrade.sh
# ⚠️ STALWART_DOMAIN must match the host's ACTUAL user domain (vhrz2392:
# example.org, contextual: sogo6.contextual-intelligence.org) — a wrong
# domain gets created in the registry and must be removed by hand.
set -euo pipefail

DOMAIN="${STALWART_DOMAIN:-example.org}"
# Same derivation as the compose service (STALWART_RECOVERY_ADMIN: admin:${STALWART_SECRET:?…}).
ADMIN="${STALWART_RECOVERY_ADMIN:-admin:${STALWART_SECRET:?STALWART_SECRET missing — set it in .env / secrets/sogo6.vault.env}}"
CTR="${STALWART_CONTAINER:-sogo6-stalwart}"
LDAP_URL="${LDAP_URL:-ldap://sogo6-ldap:389}"
LDAP_BASE_DN="${LDAP_BASE_DN:-ou=users,dc=example,dc=org}"
LDAP_BIND_DN="${LDAP_BIND_DN:-cn=admin,dc=example,dc=org}"
LDAP_BIND_SECRET_ENV="${LDAP_BIND_SECRET_ENV:-LDAP_ADMIN_PASSWORD}"
# 1 = default Log tracer -> Stdout, so the server shows up in `docker logs`
# (the stock image never creates /var/log/stalwart, i.e. file logging is lost).
LOG_STDOUT="${STALWART_LOG_STDOUT:-1}"
# 1 = image ships /opt/stalwart/webui.zip -> serve the Web Interface from there
BAKED_WEBUI="${STALWART_BAKED_WEBUI:-auto}"

command -v python3 >/dev/null || { echo "FATAL: python3 is required"; exit 1; }
docker inspect "$CTR" >/dev/null || { echo "FATAL: container $CTR not found"; exit 1; }

# Wait for the JMAP endpoint (a fresh 1.2.x store needs a few seconds longer than 0.16).
for _ in $(seq 1 40); do
  docker exec "$CTR" curl -sk -o /dev/null https://127.0.0.1:443/.well-known/jmap 2>/dev/null && break
  sleep 3
  [ "$_" = "40" ] && { echo "FATAL: $CTR: JMAP endpoint not reachable after 120s"; exit 1; }
done

# ── 1-5: converge the registry (create-or-repair, idempotent) ─────────────────
if [ "$BAKED_WEBUI" = "auto" ]; then
  if docker exec "$CTR" sh -c 'test -f /opt/stalwart/webui.zip' 2>/dev/null; then BAKED_WEBUI=1; else BAKED_WEBUI=0; fi
fi
python3 - "$CTR" "$ADMIN" "$DOMAIN" "$LDAP_URL" "$LDAP_BASE_DN" "$LDAP_BIND_DN" "$LDAP_BIND_SECRET_ENV" "$LOG_STDOUT" "$BAKED_WEBUI" <<'PY' || rc=$?
import json
import subprocess
import sys

ctr, admin, domain, ldap_url, base_dn, bind_dn, secret_env, log_stdout, baked_webui = sys.argv[1:10]
changed = False


def jmap(*calls):
    """One JMAP request; returns {type: body}. Exits on transport/protocol errors."""
    req = json.dumps({
        "using": ["urn:ietf:params:jmap:core", "urn:stalwart:jmap"],
        "methodCalls": [[f"x:{t}/{op}", {"accountId": "0", **args}, f"c{i}"]
                        for i, (t, op, args) in enumerate(calls)],
    })
    r = subprocess.run(
        ["docker", "exec", "-i", ctr, "curl", "-sk", "-u", admin,
         "-H", "Content-Type: application/json", "--data-binary", "@-",
         "https://127.0.0.1:443/jmap"],
        input=req, capture_output=True, text=True,
    )
    if r.returncode != 0:
        sys.exit(f"FATAL: curl rc={r.returncode}: {r.stderr.strip()}")
    try:
        resp = json.loads(r.stdout)
    except json.JSONDecodeError:
        sys.exit(f"FATAL: non-JSON response: {r.stdout[:200]}")
    if "methodResponses" not in resp:
        sys.exit(f"FATAL: JMAP error: {resp}")
    out = {}
    for name, body, _ in resp["methodResponses"]:
        if name == "error":
            sys.exit(f"FATAL: JMAP error: {body}")
        out[name[2:].split("/")[0]] = body
        if isinstance(body, dict) and body.get("notUpdated"):
            sys.exit(f"FATAL: update rejected for {name}: {body['notUpdated']}")
        if isinstance(body, dict) and body.get("notCreated"):
            sys.exit(f"FATAL: create rejected for {name}: {body['notCreated']}")
    return out


def set_(t, **args):
    return jmap((t, "set", args))[t]


# 1. LDAP directory (created on a fresh store, kept if present)
dirs = jmap(("Directory", "get", {"ids": None}))["Directory"]["list"]
if dirs:
    dir_id = dirs[0]["id"]
    if len(dirs) > 1:
        print(f"WARNING: {len(dirs)} directories in registry, using {dir_id}")
    print(f"Directory: {dir_id} (existing)")
    # 1b. Repair the login filter placeholder if a migration mangled it
    if "{username}" not in dirs[0].get("filterLogin", ""):
        set_("Directory", update={dir_id: {
            "filterLogin": "(|(uid={username})(mail={username}))"}})
        print("  filterLogin restored")
        changed = True
else:
    created = set_("Directory", create={"ldap": {
        "@type": "Ldap",
        "description": f"LDAP directory for {domain} users",
        "url": ldap_url,
        "baseDn": base_dn,
        "bindDn": bind_dn,
        # secret comes from the container env -> nothing sensitive in the registry
        "bindSecret": {"@type": "EnvironmentVariable", "variableName": secret_env},
        "filterLogin": "(|(uid={username})(mail={username}))",
    }})["created"]["ldap"]
    # 0.16 answers with the bare id string, 1.2.x with {"id": ...}
    dir_id = created["id"] if isinstance(created, dict) else created
    print(f"Directory: {dir_id} (created, bind secret from env ${secret_env})")
    changed = True

# 2. Default auth directory: point the Authentication singleton at the LDAP dir
auth = jmap(("Authentication", "get", {"ids": ["singleton"]}))["Authentication"]["list"]
if not auth:
    sys.exit("FATAL: no Authentication singleton in registry")
if auth[0].get("directoryId") != dir_id:
    set_("Authentication", update={"singleton": {"directoryId": dir_id}})
    print(f"Authentication singleton -> {dir_id}")
    changed = True
else:
    print("Authentication singleton already set")

# 3. Login domain object (silently tolerated if it already exists)
names = {d["name"] for d in jmap(("Domain", "get", {"ids": None}))["Domain"]["list"]}
if domain not in names:
    set_("Domain", create={"d": {"name": domain}})
    print(f"Domain created: {domain}")
    changed = True
else:
    print(f"Domain already present: {domain}")

# 4. Listeners: sogo6-server needs clear-text IMAP 143 (private compose network).
#    1.2.x's safe defaults open only 25/465/993/995/4190/443/8080 -> add `imap`,
#    same definition the 0.16 stock image shipped with (useTls=false).
listeners = jmap(("NetworkListener", "get", {"ids": None}))["NetworkListener"]["list"]
wanted = {
    # no implicit-TLS property: its JMAP name differs between lines
    # (0.16 `tlsImplicit`, 1.2.x `implicitTls`) and it defaults to false anyway
    "imap": {"name": "imap", "bind": {"[::]:143": True}, "protocol": "imap",
             "useTls": False},
}
create = {k: v for k, v in wanted.items() if k not in {l["name"] for l in listeners}}
if create:
    set_("NetworkListener", create=create)
    print(f"NetworkListener created: {', '.join(create)}")
    changed = True
else:
    print("NetworkListener imap already present")

# 5. Clear-text IMAP auth (see C)
imap = jmap(("Imap", "get", {"ids": ["singleton"]}))["Imap"]["list"]
if not (imap and imap[0].get("allowPlainTextAuth")):
    set_("Imap", update={"singleton": {"allowPlainTextAuth": True}})
    print("Imap.allowPlainTextAuth -> true")
    changed = True
else:
    print("Imap.allowPlainTextAuth already true")

# 6. Logging: a fresh store gets a file tracer under /var/log/stalwart, a path
#    that does not exist in the container -> every log line is lost. Point the
#    default tracer at stdout instead (skip with STALWART_LOG_STDOUT=0).
if log_stdout == "1":
    tracers = jmap(("Tracer", "get", {"ids": None}))["Tracer"]["list"]
    for t in tracers:
        if t.get("@type") == "Log":
            set_("Tracer", update={t["id"]: {"@type": "Stdout"}})
            print(f"Tracer {t['id']}: Log -> Stdout (docker logs)")
            changed = True

# 7. Web Interface bundle baked into the image (deploy/stalwart-rewrite/image.nix):
#    serve it from file:// instead of fetching it from GitHub on every start
#    (which fails on hosts without direct internet access).
if baked_webui == "1":
    for app in jmap(("Application", "get", {"ids": None}))["Application"]["list"]:
        if app.get("resourceUrl") != "file:///opt/stalwart/webui.zip":
            set_("Application", update={app["id"]: {"resourceUrl": "file:///opt/stalwart/webui.zip"}})
            print(f"Application {app['id']}: resourceUrl -> file:///opt/stalwart/webui.zip")
            changed = True

if not changed:
    print("Registry already converged.")
sys.exit(3 if changed else 0)  # 3 = registry changed -> the server must be restarted
PY

# ── Restart so listeners/auth pick up the registry (only if something changed),
#    then verify ──────────────────────────────────────────────────────────────
case "${rc:-0}" in
  3)
    echo "Restarting $CTR ..."
    docker restart "$CTR" >/dev/null
    for _ in $(seq 1 30); do
      h=$(docker inspect "$CTR" --format '{{.State.Health.Status}}' 2>/dev/null || echo "?")
      [ "$h" = "healthy" ] && break
      sleep 3
    done
    ;;
  0) echo "No registry changes — restart skipped." ;;
  *) echo "FATAL: registry convergence failed (rc=$rc)"; exit "$rc" ;;
esac
docker inspect "$CTR" --format 'Health: {{.State.Health.Status}}'
# Clear-text IMAP login as the server does it (sogo6-server -> sogo6-stalwart:143).
# The Nix server image has no bash/nc/openssl, only /venv/bin/python; the Dockerfile
# image has bash. Prefer the server's own interpreter, then bash, then the host.
IMAP_PROBE='import sys, imaplib
im = imaplib.IMAP4(sys.argv[1], 143, timeout=10)
typ, _ = im.login(sys.argv[2], sys.argv[3]); im.logout()
print("LOGIN", typ); sys.exit(0 if typ == "OK" else 1)'
echo "Verify clear-text IMAP login from the compose network (expect: LOGIN OK):"
# Password is never hardcoded: SEED_USER_PASS comes from the vault-backed
# seed step in CI (see .github/workflows/test.yml); set it manually otherwise.
if [ -z "${SEED_USER_PASS:-}" ]; then
  echo "FATAL: SEED_USER_PASS not set (export the testuser seed password from secrets/sogo6.vault.env)"; exit 1
fi
if docker exec sogo6-server test -x /venv/bin/python 2>/dev/null; then
  printf %s "$IMAP_PROBE" | docker exec -i sogo6-server /venv/bin/python - "$CTR" "testuser@$DOMAIN" "$SEED_USER_PASS"
elif docker exec sogo6-server sh -c 'command -v bash >/dev/null' 2>/dev/null; then
  printf 'a1 LOGIN testuser@%s %s\r\na2 LOGOUT\r\n' "$DOMAIN" "$SEED_USER_PASS" \
    | docker exec -i -e IMAP_HOST="$CTR" sogo6-server bash -c 'exec 3<>/dev/tcp/$IMAP_HOST/143; cat >&3; timeout 5 cat <&3' | tr -d '\r' | grep -m1 '^a1 '
else
  python3 -c "$IMAP_PROBE" "${STALWART_IMAP_HOST:-127.0.0.1}" "testuser@$DOMAIN" "$SEED_USER_PASS"
fi || { echo "FATAL: clear-text IMAP login against $CTR failed (Imap.allowPlainTextAuth?)"; exit 1; }
echo "Verify IMAPS: (printf 'a LOGIN user@%s pw\r\nb LIST \"\" \"*\"\r\n' \"$DOMAIN\") | openssl s_client -connect 127.0.0.1:20993 -quiet" # IMAPS port per compose
