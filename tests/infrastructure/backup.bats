#!/usr/bin/env bats

setup() {
    export project_root
    project_root="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    export COMPOSE_FILE="$BATS_TEST_DIRNAME/fixtures/backup.compose.yaml"
    export COMPOSE_PROJECT_NAME="cookiecraft-backup-${BATS_ROOT_PID:-$$}-$RANDOM"
    export COMPOSE_DISABLE_ENV_FILE=1
    unset COMPOSE_ENV_FILES COMPOSE_PROFILES
    docker compose up -d --wait --wait-timeout 45 db
    # Destructive fixture queries only run against this dedicated database.
    [ "$(query cookies_backup_test 'SELECT current_database()')" = cookies_backup_test ]
}

teardown() {
    [[ "${COMPOSE_PROJECT_NAME:-}" == cookiecraft-backup-* ]] || return 1
    docker compose down -v
}

query() {
    docker compose exec -T db psql --no-psqlrc --set ON_ERROR_STOP=1 \
        --username cookiecraft_test --dbname "$1" --tuples-only --no-align --command "$2"
}

@test "backup publishes one complete custom archive with private permissions" {
    backups="$BATS_TEST_TMPDIR/backups"

    run "$project_root/ops/backup.sh" "$backups"
    [ "$status" -eq 0 ]
    archives=("$backups"/cookiecraft-*.dump)
    [ "${#archives[@]}" -eq 1 ]
    [ -s "${archives[0]}" ]
    [ "$(find "$backups" -maxdepth 0 -perm 700 -print)" = "$backups" ]
    [ "$(find "${archives[0]}" -perm 600 -print)" = "${archives[0]}" ]
    docker compose exec -T db pg_restore --list < "${archives[0]}"
}

@test "failed pg_dump leaves neither a reported success nor a partial archive" {
    backups="$BATS_TEST_TMPDIR/backups"
    query postgres 'ALTER DATABASE cookies_backup_test WITH ALLOW_CONNECTIONS false'

    run "$project_root/ops/backup.sh" "$backups"
    [ "$status" -eq 1 ]
    [[ "$output" == *'PostgreSQL backup failed; no archive was published.'* ]]
    [ -z "$(find "$backups" -mindepth 1 -print)" ]
}

@test "retention removes expired automatic archives and keeps other files" {
    backups="$BATS_TEST_TMPDIR/backups"
    mkdir -m 700 "$backups"
    expired="$backups/cookiecraft-20200101T010000Z.01234567.dump"
    manual="$backups/manual.dump"
    recent="$backups/cookiecraft-20200101T010001Z.01234567.dump"
    touch -t 202001010100 "$expired" "$manual"
    touch "$recent"

    run env BACKUP_RETENTION_DAYS=2 "$project_root/ops/backup.sh" "$backups"
    [ "$status" -eq 0 ]
    [ ! -e "$expired" ]
    [ -f "$manual" ]
    [ -f "$recent" ]
}

@test "restore uses a new empty database and preserves the later source data" {
    backups="$BATS_TEST_TMPDIR/backups"
    query cookies_backup_test 'CREATE TABLE backup_probe (id integer PRIMARY KEY)'
    query cookies_backup_test 'INSERT INTO backup_probe VALUES (42)'
    "$project_root/ops/backup.sh" "$backups"
    archive=("$backups"/cookiecraft-*.dump)
    query cookies_backup_test 'INSERT INTO backup_probe VALUES (100)'
    [ "$(query postgres "SELECT COUNT(*) FROM pg_database WHERE datname = 'cookies_restore_test'")" = 0 ]

    run "$project_root/ops/restore.sh" "${archive[0]}" cookies_restore_test
    [ "$status" -eq 0 ]
    [ "$(query cookies_restore_test 'SELECT id FROM backup_probe')" = 42 ]
    [ "$(query cookies_backup_test 'SELECT id FROM backup_probe ORDER BY id')" = $'42\n100' ]

    # Neither a repeated restore into an existing target nor restoring over the source is permitted.
    run "$project_root/ops/restore.sh" "${archive[0]}" cookies_restore_test
    [ "$status" -ne 0 ]
    run "$project_root/ops/restore.sh" "${archive[0]}" cookies_backup_test
    [ "$status" -ne 0 ]
    [[ "$output" == *'Restore target must differ from the live database.'* ]]
    [ "$(query cookies_backup_test 'SELECT id FROM backup_probe ORDER BY id')" = $'42\n100' ]
}

@test "backup monitoring reports stale and absent archives but passes on a fresh dump" {
    backups="$BATS_TEST_TMPDIR/backups"

    run "$project_root/ops/check-backup.sh" "$backups"
    [ "$status" -eq 1 ]
    [ "$output" = 'No recent PostgreSQL backup was found.' ]

    "$project_root/ops/backup.sh" "$backups"
    archive=("$backups"/cookiecraft-*.dump)
    touch -t 202001010100 "${archive[0]}"
    touch "$backups/cookiecraft-20200101T010000Z.01234567.dump"

    run "$project_root/ops/check-backup.sh" "$backups"
    [ "$status" -eq 1 ]
    [ "$output" = 'No recent PostgreSQL backup was found.' ]

    "$project_root/ops/backup.sh" "$backups"
    run "$project_root/ops/check-backup.sh" "$backups"
    [ "$status" -eq 0 ]
    [ "$output" = 'A recent PostgreSQL backup is present.' ]
}
