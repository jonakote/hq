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
# convention is superseded for new services (see openproject/multica notes
# below) — kept here only for hindsight/privatebin, which predate the
# no-default-credential rule.
#
# openproject/ is the one exception among existing apps: its role name is
# configurable via OPENPROJECT_DB_USER/OPENPROJECT_DB_PASSWORD rather than a
# fixed "openproject" literal, so this script creates whatever role name
# OPENPROJECT_DB_USER resolves to. Set it to a NEW name before first boot —
# never the name of an existing role in this instance (especially not the
# Postgres superuser's own username) — or this script's IF NOT EXISTS check
# just skips creating anything and openproject/ ends up authenticating as
# that other, unrelated role.
#
# multica/'s role name is configurable via MULTICA_DB_USER — plain ${VAR},
# no default, per the no-placeholder-default rule for new services (unlike
# OPENPROJECT_DB_USER above, which predates that rule and keeps a sane
# default). Its password (MULTICA_DB_PASSWORD) follows the same rule. No
# other service shares this role. The database name itself stays the fixed
# literal "multica" even though the owning role name is configurable — same
# pattern as openproject/ above. Unlike hindsight, multica does not need the
# `vector` extension.
set -euo pipefail

OPENPROJECT_ROLE="${OPENPROJECT_DB_USER:-openproject}"
MULTICA_ROLE="${MULTICA_DB_USER}"

psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" <<-EOSQL
  DO \$\$
  BEGIN
    IF NOT EXISTS (SELECT FROM pg_catalog.pg_roles WHERE rolname = 'hindsight') THEN
      CREATE ROLE hindsight WITH LOGIN PASSWORD '${HINDSIGHT_DB_PASSWORD:-hindsight}';
    END IF;
    IF NOT EXISTS (SELECT FROM pg_catalog.pg_roles WHERE rolname = 'privatebin') THEN
      CREATE ROLE privatebin WITH LOGIN PASSWORD '${PRIVATEBIN_DB_PASSWORD:-privatebin}';
    END IF;
    IF NOT EXISTS (SELECT FROM pg_catalog.pg_roles WHERE rolname = '${OPENPROJECT_ROLE}') THEN
      CREATE ROLE "${OPENPROJECT_ROLE}" WITH LOGIN PASSWORD '${OPENPROJECT_DB_PASSWORD}';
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

# openproject's database name ("openproject") is fixed even though its
# owning role name is configurable (OPENPROJECT_DB_USER) — see the comment
# above.
exists=$(psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" -tAc \
  "SELECT 1 FROM pg_database WHERE datname = 'openproject'")
if [ "$exists" != "1" ]; then
  createdb --username "$POSTGRES_USER" --owner "$OPENPROJECT_ROLE" openproject
fi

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
