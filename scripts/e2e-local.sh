#!/usr/bin/env bash
# e2e-local.sh — run Playwright against a fresh LOCAL Supabase stack (Docker).
#
#   ./scripts/e2e-local.sh                          # every spec
#   ./scripts/e2e-local.sh e2e/home.spec.ts         # any playwright args
#   KEEP_STACK=1 ./scripts/e2e-local.sh e2e/x.ts    # leave the stack running
#
# Production is never touched: every value the app, the auth service and the
# tests read is taken from `supabase status` and written to .env.e2e-local
# (gitignored), exported, and checked to point at 127.0.0.1 / localhost
# before Playwright starts. The repo-root .env.local is not read here.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

SUPABASE_CLI="npx -y supabase@3.4.0"
ENV_FILE="$ROOT/.env.e2e-local"
APP_PORT=5299
API_PORT=8797
E2E_EMAIL_DOMAIN="peopleos.test"
E2E_ADMIN_EMAIL="e2e-admin@${E2E_EMAIL_DOMAIN}"
# Local-only throwaway password; the stack is rebuilt for every run.
E2E_USER_PASSWORD="E2e-Local-Only-1!"

log() { printf '[e2e-local] %s\n' "$*"; }
die() { printf '[e2e-local] ERROR: %s\n' "$*" >&2; exit 1; }

is_local_url() {
  case "$1" in
    http://127.0.0.1|http://127.0.0.1:*|http://127.0.0.1/*) return 0 ;;
    http://localhost|http://localhost:*|http://localhost/*) return 0 ;;
    *) return 1 ;;
  esac
}

stop_stack() {
  if [ "${KEEP_STACK:-}" = "1" ]; then
    log "KEEP_STACK=1: leaving the local stack running (stop: $SUPABASE_CLI stop --no-backup)."
    return
  fi
  log "Stopping the local stack…"
  $SUPABASE_CLI stop --no-backup >/dev/null 2>&1 || log "supabase stop failed; check 'docker ps'."
}

command -v psql >/dev/null || die "psql is not installed."
command -v docker >/dev/null || die "docker is not installed."
docker info >/dev/null 2>&1 || die "Docker is not running."

trap stop_stack EXIT

# ------------------------------------------------------------- 1. the stack
log "Starting the local Supabase stack…"
$SUPABASE_CLI start

# `status -o env` prints KEY="value" lines; read only the ones we need.
STATUS="$($SUPABASE_CLI status -o env 2>/dev/null)"
status_value() {
  printf '%s\n' "$STATUS" | sed -n "s/^$1=\"\{0,1\}\([^\"]*\)\"\{0,1\}\$/\1/p" | head -n 1
}
LOCAL_API_URL="$(status_value API_URL)"
LOCAL_DB_URL="$(status_value DB_URL)"
LOCAL_PUBLISHABLE_KEY="$(status_value PUBLISHABLE_KEY)"
LOCAL_SECRET_KEY="$(status_value SECRET_KEY)"
[ -n "$LOCAL_PUBLISHABLE_KEY" ] || LOCAL_PUBLISHABLE_KEY="$(status_value ANON_KEY)"
[ -n "$LOCAL_SECRET_KEY" ] || LOCAL_SECRET_KEY="$(status_value SERVICE_ROLE_KEY)"

[ -n "$LOCAL_API_URL" ] || die "supabase status gave no API_URL."
[ -n "$LOCAL_DB_URL" ] || die "supabase status gave no DB_URL."
[ -n "$LOCAL_PUBLISHABLE_KEY" ] || die "supabase status gave no publishable/anon key."
[ -n "$LOCAL_SECRET_KEY" ] || die "supabase status gave no secret/service key."
is_local_url "$LOCAL_API_URL" || die "API_URL '$LOCAL_API_URL' is not local."
case "$LOCAL_DB_URL" in
  postgresql://*@127.0.0.1:*|postgresql://*@localhost:*) ;;
  *) die "DB_URL is not local." ;;
esac

# --------------------------------------------------------- 2. migrations
# `supabase start` applies supabase/migrations on a fresh database and records
# each version in supabase_migrations.schema_migrations. Apply (with psql)
# only what is not recorded there, so nothing ever runs twice.
applied_versions() {
  psql "$LOCAL_DB_URL" -X -At -v ON_ERROR_STOP=1 -c \
    "select version from supabase_migrations.schema_migrations" 2>/dev/null || true
}
APPLIED="$(applied_versions)"
PENDING=0
for f in "$ROOT"/supabase/migrations/*.sql; do
  name="$(basename "$f")"
  version="${name%%_*}"
  if printf '%s\n' "$APPLIED" | grep -qx "$version"; then continue; fi
  PENDING=$((PENDING + 1))
  log "Applying $name…"
  psql "$LOCAL_DB_URL" -X -q -v ON_ERROR_STOP=1 -f "$f" \
    || die "Migration $name failed on the local stack (not edited; see the error above)."
  psql "$LOCAL_DB_URL" -X -q -v ON_ERROR_STOP=1 -c \
    "create schema if not exists supabase_migrations;
     create table if not exists supabase_migrations.schema_migrations (version text primary key, statements text[], name text);
     insert into supabase_migrations.schema_migrations (version, name) values ('$version', '${name%.sql}') on conflict do nothing;" \
    >/dev/null
done
log "Migrations: $(printf '%s\n' "$APPLIED" | grep -c . || true) applied by supabase start, $PENDING applied here."

# --------------------------------------------------------------- 3. seed
log "Creating the e2e auth users…"
SUPABASE_URL="$LOCAL_API_URL" SUPABASE_SECRET_KEY="$LOCAL_SECRET_KEY" \
  E2E_USER_PASSWORD="$E2E_USER_PASSWORD" node "$ROOT/scripts/e2e-local-seed.mjs"
log "Seeding company, people and grants…"
psql "$LOCAL_DB_URL" -X -q -v ON_ERROR_STOP=1 -f "$ROOT/supabase/tests/seed-e2e.sql"

# ------------------------------------------------------ 4. the environment
# Every key must be non-empty: server/src/env.ts falls back to the repo
# .env.local (PRODUCTION) for an empty process value.
cat > "$ENV_FILE" <<EOF
# Written by scripts/e2e-local.sh — LOCAL Supabase stack only. Do not edit.
VITE_SUPABASE_URL=$LOCAL_API_URL
VITE_SUPABASE_PUBLISHABLE_KEY=$LOCAL_PUBLISHABLE_KEY
SUPABASE_URL=$LOCAL_API_URL
SUPABASE_PUBLISHABLE_KEY=$LOCAL_PUBLISHABLE_KEY
SUPABASE_SECRET_KEY=$LOCAL_SECRET_KEY
SUPABASE_JWKS_URL=$LOCAL_API_URL/auth/v1/.well-known/jwks.json
SUPABASE_DB_URL=$LOCAL_DB_URL
APP_BASE_URL=http://localhost:$APP_PORT
COMPANY_EMAIL_DOMAINS=$E2E_EMAIL_DOMAIN
EMAIL_FROM=e2e@$E2E_EMAIL_DOMAIN
RESEND_API_KEY=re_local_disabled
TEST_USER_EMAIL=$E2E_ADMIN_EMAIL
TEST_USER_PASSWORD=$E2E_USER_PASSWORD
PORT=$API_PORT
E2E_API_PORT=$API_PORT
EOF
chmod 600 "$ENV_FILE"

set -a
# shellcheck disable=SC1090
. "$ENV_FILE"
set +a
export E2E_TARGET=local
unset E2E_ALLOW_PRODUCTION

# ---------------------------------------------------------------- 5. guard
for key in VITE_SUPABASE_URL VITE_SUPABASE_PUBLISHABLE_KEY SUPABASE_URL SUPABASE_PUBLISHABLE_KEY \
  SUPABASE_SECRET_KEY SUPABASE_JWKS_URL SUPABASE_DB_URL APP_BASE_URL COMPANY_EMAIL_DOMAINS \
  EMAIL_FROM RESEND_API_KEY TEST_USER_EMAIL TEST_USER_PASSWORD; do
  [ -n "${!key:-}" ] || die "$key is empty; refusing to run (the server would fall back to .env.local)."
done
if ! is_local_url "$SUPABASE_URL" || ! is_local_url "$VITE_SUPABASE_URL"; then
  echo "[e2e-local] Refusing to run Playwright: SUPABASE_URL ($SUPABASE_URL) and" >&2
  echo "[e2e-local] VITE_SUPABASE_URL ($VITE_SUPABASE_URL) must start with http://127.0.0.1 or http://localhost." >&2
  exit 1
fi

# ----------------------------------------------------------- 6. playwright
log "Running Playwright against $SUPABASE_URL (app :$APP_PORT, auth service :$API_PORT)…"
cd "$ROOT/app"
npx playwright test "$@"
