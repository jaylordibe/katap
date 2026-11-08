#!/bin/sh
# Runs once, when the database volume is first initialised (docker-entrypoint-initdb.d).
#
# Creates the application's own role and its database (lib/app-database.sql), named
# by APP_DB_USER and APP_DB_NAME in <component>.db.env (both `app` when unset, as
# every component made before they existed has). The application connects as this
# role, which owns its database and nothing else; the `postgres` superuser password
# stays in <component>.db.env, which only the database container reads.
set -eu

user="${APP_DB_USER:-app}"
db="${APP_DB_NAME:-app}"
psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname postgres \
    -v app_password="$APP_DB_PASSWORD" -v user="$user" <<'SQL'
CREATE ROLE :"user" LOGIN PASSWORD :'app_password';
SQL
psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname postgres -v db="$db" -v owner="$user" -f /katap/app-database.sql
