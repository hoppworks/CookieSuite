#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 2 ]]; then
    printf 'Usage: %s dump-file new-database-name\n' "${0##*/}" >&2
    exit 2
fi

archive=$1
target=$2
if [[ ! -r "$archive" || ! -f "$archive" || ! -s "$archive" ]]; then
    printf 'Restore requires a readable, non-empty PostgreSQL archive.\n' >&2
    exit 2
fi
# A simple identifier keeps the destination distinct from a libpq connection string.
if [[ ! "$target" =~ ^[a-z][a-z0-9_]{0,62}$ ]]; then
    printf 'Restore requires a lowercase database name with up to 63 letters, digits or underscores.\n' >&2
    exit 2
fi

docker compose exec -T db sh -eu -c '
    target=$1
    if [ "$target" = "${POSTGRES_DB:?POSTGRES_DB is required}" ]; then
        printf "Restore target must differ from the live database.\n" >&2
        exit 2
    fi
    user="${POSTGRES_USER:?POSTGRES_USER is required}"
    export PGPASSWORD="${POSTGRES_PASSWORD:?POSTGRES_PASSWORD is required}"

    # Creating the database from template0 also makes any existing name fail before importing.
    createdb --host=/var/run/postgresql --username="$user" --no-password \
        --maintenance-db=postgres --template=template0 -- "$target" </dev/null
    if ! pg_restore --host=/var/run/postgresql --username="$user" --no-password --dbname="$target" \
        --single-transaction --exit-on-error --no-owner --no-acl; then
        printf "Restore failed after creating the new database. Inspect it before retrying.\n" >&2
        exit 1
    fi
' restore "$target" < "$archive"

printf 'PostgreSQL archive restored into a new database.\n'
