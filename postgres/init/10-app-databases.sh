#!/bin/bash
# Provisions one role + database per app sharing this Postgres instance.
#
# Postgres only runs files in /docker-entrypoint-initdb.d on a brand-new,
# empty data volume (first-ever container start). If postgres-data already
# has data, this will NOT run automatically — apply it by hand instead:
#
#   docker compose exec -T postgres bash < init/10-app-databases.sh
#
# (or copy/paste the SQL block below into `docker compose exec postgres
# psql -U postgres`). It's idempotent — safe to re-run.
#
# Passwords default to the app name for convenience, matching this repo's
# ${VAR:-default} convention; override via the same-named env var passed to
# the postgres service before first boot, or after the fact with
# `ALTER ROLE <app> WITH PASSWORD '...'`. This older default-password
# convention is superseded for new services (see multica's notes
# below) — kept here only for hindsight/privatebin, which predate the
# no-default-credential rule.
#
# multica/'s role name is configurable via MULTICA_DB_USER — plain ${VAR},
# no default, per the no-placeholder-default rule for new services. Its
# password (MULTICA_DB_PASSWORD) follows the same rule. No other service
# shares this role. The database name itself stays the fixed literal
# "multica" even though the owning role name is configurable. Unlike
# hindsight, multica does not need the `vector` extension.
#
# COLLISION RISK (hit in production on this instance): MULTICA_DB_USER
# must be a NEW role name, never the name of a role that already exists in
# this shared Postgres instance — especially never this instance's own
# superuser (the value of POSTGRES_USER, set on the postgres/ service
# itself). If it collides, the "IF NOT EXISTS" check below silently skips
# CREATE ROLE and multica ends up authenticating AS that other role
# instead of getting its own — on this repo's live deployment,
# MULTICA_DB_USER was set to the same value as POSTGRES_USER, so any
# future "rotate multica's DB password" would actually be an
# `ALTER ROLE` on the Postgres superuser itself. The guard below aborts
# the whole script rather than let this happen silently again; fix a
# collision by changing MULTICA_DB_USER in Coolify to an unused name
# before redeploying, not by editing this script.
set -euo pipefail

MULTICA_ROLE="${MULTICA_DB_USER}"

if [ "${MULTICA_ROLE}" = "${POSTGRES_USER}" ]; then
  echo "FATAL: MULTICA_DB_USER ('${MULTICA_ROLE}') is the same as POSTGRES_USER" >&2
  echo "(this instance's own superuser). Pick a different, unused role name" >&2
  echo "for MULTICA_DB_USER in Coolify and redeploy — see the comment above" >&2
  echo "this check for why reusing the superuser's name is unsafe." >&2
  exit 1
fi

psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" <<-EOSQL
  DO \$\$
  BEGIN
    IF NOT EXISTS (SELECT FROM pg_catalog.pg_roles WHERE rolname = 'hindsight') THEN
      CREATE ROLE hindsight WITH LOGIN PASSWORD '${HINDSIGHT_DB_PASSWORD:-hindsight}';
    END IF;
    IF NOT EXISTS (SELECT FROM pg_catalog.pg_roles WHERE rolname = 'privatebin') THEN
      CREATE ROLE privatebin WITH LOGIN PASSWORD '${PRIVATEBIN_DB_PASSWORD:-privatebin}';
    END IF;
    IF NOT EXISTS (SELECT FROM pg_catalog.pg_roles WHERE rolname = '${MULTICA_ROLE}') THEN
      CREATE ROLE "${MULTICA_ROLE}" WITH LOGIN PASSWORD '${MULTICA_DB_PASSWORD}';
    END IF;
  END
  \$\$;
EOSQL

for db in hindsight privatebin; do
  exists=$(psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" -tAc \
    "SELECT 1 FROM pg_database WHERE datname = '${db}'")
  if [ "$exists" != "1" ]; then
    createdb --username "$POSTGRES_USER" --owner "$db" "$db"
  fi
done

# multica's database name ("multica") is fixed even though its owning role
# name is configurable (MULTICA_DB_USER) — see the comment above.
exists=$(psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" -tAc \
  "SELECT 1 FROM pg_database WHERE datname = 'multica'")
if [ "$exists" != "1" ]; then
  createdb --username "$POSTGRES_USER" --owner "$MULTICA_ROLE" multica
fi

# hindsight needs pgvector available in its own database.
psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname hindsight \
  -c 'CREATE EXTENSION IF NOT EXISTS vector;'
