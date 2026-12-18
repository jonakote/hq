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
# `ALTER ROLE <app> WITH PASSWORD '...'`.
#
# plane/ is the one exception: its role name is configurable via
# PLANE_DB_USER (shared with its RabbitMQ credential — see
# plane/docker-compose.yml's header comment) rather than a fixed "plane"
# literal, so this script creates whatever role name PLANE_DB_USER
# resolves to. Set PLANE_DB_USER to a NEW name before first boot — never
# the name of an existing role in this instance (especially not the
# Postgres superuser's own username) — or this script's IF NOT EXISTS
# check just skips creating anything and plane/ ends up authenticating as
# that other, unrelated role.
#
# openproject/ follows the same configurable-role shape as plane's, via
# OPENPROJECT_DB_USER/OPENPROJECT_DB_PASSWORD (no RabbitMQ involved there,
# just the one credential pair) — same collision warning applies: pick a
# NEW role name, never an existing one.
set -euo pipefail

PLANE_ROLE="${PLANE_DB_USER:-plane}"
OPENPROJECT_ROLE="${OPENPROJECT_DB_USER:-openproject}"

psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" <<-EOSQL
  DO \$\$
  BEGIN
    IF NOT EXISTS (SELECT FROM pg_catalog.pg_roles WHERE rolname = 'hindsight') THEN
      CREATE ROLE hindsight WITH LOGIN PASSWORD '${HINDSIGHT_DB_PASSWORD:-hindsight}';
    END IF;
    IF NOT EXISTS (SELECT FROM pg_catalog.pg_roles WHERE rolname = 'privatebin') THEN
      CREATE ROLE privatebin WITH LOGIN PASSWORD '${PRIVATEBIN_DB_PASSWORD:-privatebin}';
    END IF;
    IF NOT EXISTS (SELECT FROM pg_catalog.pg_roles WHERE rolname = '${PLANE_ROLE}') THEN
      CREATE ROLE "${PLANE_ROLE}" WITH LOGIN PASSWORD '${PLANE_DB_PASSWORD}';
    END IF;
    IF NOT EXISTS (SELECT FROM pg_catalog.pg_roles WHERE rolname = '${OPENPROJECT_ROLE}') THEN
      CREATE ROLE "${OPENPROJECT_ROLE}" WITH LOGIN PASSWORD '${OPENPROJECT_DB_PASSWORD}';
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

# plane's database name ("plane") is fixed even though its owning role
# name is configurable (PLANE_DB_USER) — see the comment above.
exists=$(psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" -tAc \
  "SELECT 1 FROM pg_database WHERE datname = 'plane'")
if [ "$exists" != "1" ]; then
  createdb --username "$POSTGRES_USER" --owner "$PLANE_ROLE" plane
fi

# openproject's database name ("openproject") is fixed the same way, with
# its owning role configurable via OPENPROJECT_DB_USER — see the comment
# above.
exists=$(psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" -tAc \
  "SELECT 1 FROM pg_database WHERE datname = 'openproject'")
if [ "$exists" != "1" ]; then
  createdb --username "$POSTGRES_USER" --owner "$OPENPROJECT_ROLE" openproject
fi

# hindsight needs pgvector available in its own database specifically.
psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname hindsight \
  -c 'CREATE EXTENSION IF NOT EXISTS vector;'
