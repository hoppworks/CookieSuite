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
    lookalike="$backups/cookiecraft-manuelleTkopienZ.archiv01.dump"
    recent="$backups/cookiecraft-20200101T010001Z.01234567.dump"
    bad_suffix="$backups/cookiecraft-20200101T010002Z.012345-7.dump"
    pending="$backups/.cookiecraft-20200101T010003Z.01234567"
    empty="$backups/cookiecraft-20200101T010004Z.01234567.dump"
    symlink="$backups/cookiecraft-20200101T010005Z.01234567.dump"
    for file in "$expired" "$manual" "$lookalike" "$recent" "$bad_suffix" "$pending"; do
        printf 'fixture\n' > "$file"
    done
    touch "$empty"
    chmod 600 "$expired" "$manual" "$lookalike" "$recent" "$bad_suffix" "$pending" "$empty"
    touch -t 202001010100 "$expired" "$manual" "$lookalike" "$bad_suffix" "$pending" "$empty"
    ln -s "$manual" "$symlink"
    touch -h -t 202001010100 "$symlink"

    run env BACKUP_RETENTION_DAYS=2 "$project_root/ops/backup.sh" "$backups"
    [ "$status" -eq 0 ]
    [ ! -e "$expired" ]
    [ -f "$manual" ]
    [ -f "$recent" ]
    [ "$(cat "$lookalike")" = fixture ]
    [ -f "$bad_suffix" ]
    [ -f "$pending" ]
    [ -f "$empty" ]
    [ -L "$symlink" ]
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

@test "backup freshness rejects a similarly named manual archive and unfinished files" {
    backups="$BATS_TEST_TMPDIR/backups"
    mkdir -m 700 "$backups"
    manual="$backups/cookiecraft-manuelleTkopienZ.archiv01.dump"
    printf 'manual backup\n' > "$manual"
    chmod 600 "$manual"

    run "$project_root/ops/check-backup.sh" "$backups"
    [ "$status" -eq 1 ]
    [ "$output" = 'No recent PostgreSQL backup was found.' ]

    bad_suffix="$backups/cookiecraft-20200101T010000Z.012345-7.dump"
    pending="$backups/.cookiecraft-20200101T010000Z.01234567"
    empty="$backups/cookiecraft-20200101T010000Z.01234567.dump"
    printf 'fixture\n' > "$bad_suffix"
    printf 'unpublished archive\n' > "$pending"
    touch "$empty"
    chmod 600 "$bad_suffix" "$pending" "$empty"
    ln -s "$manual" "$backups/cookiecraft-20200101T010001Z.01234567.dump"

    run "$project_root/ops/check-backup.sh" "$backups"
    [ "$status" -eq 1 ]
    [ "$output" = 'No recent PostgreSQL backup was found.' ]
}

@test "truncated successful dump is discarded before publication or retention" {
    backups="$BATS_TEST_TMPDIR/backups"
    query cookies_backup_test 'CREATE TABLE backup_probe (id integer PRIMARY KEY)'
    query cookies_backup_test 'INSERT INTO backup_probe SELECT generate_series(1, 512)'
    "$project_root/ops/backup.sh" "$backups"
    archives=("$backups"/cookiecraft-*.dump)
    [ "${#archives[@]}" -eq 1 ]
    good="${archives[0]}"
    touch -t 202001010100 "$good"
    expected_digest=$(openssl dgst -sha256 < "$good")

    broken="$BATS_TEST_TMPDIR/truncated.dump"
    bytes=$(wc -c < "$good")
    [ "$bytes" -gt 256 ]
    head -c "$((bytes - 256))" "$good" > "$broken"
    run docker compose exec -T db pg_restore --exit-on-error --file=/dev/null < "$broken"
    [ "$status" -ne 0 ]

    # Emulate a successful dump with damaged output. All other Docker calls use the fixture.
    mkdir "$BATS_TEST_TMPDIR/bin"
    cat > "$BATS_TEST_TMPDIR/bin/docker" <<'STUB'
#!/usr/bin/env bash
set -eu
if [[ $# -eq 8 && "$1 $2 $3 $4 $5 $6 $7" == 'compose exec -T db sh -eu -c' && $8 == *'exec pg_dump'* ]]; then
    exec cat "$TRUNCATED_DUMP"
fi
exec "$REAL_DOCKER" "$@"
STUB
    chmod 700 "$BATS_TEST_TMPDIR/bin/docker"

    run env "PATH=$BATS_TEST_TMPDIR/bin:$PATH" "REAL_DOCKER=$(command -v docker)" "TRUNCATED_DUMP=$broken" \
        BACKUP_RETENTION_DAYS=2 "$project_root/ops/backup.sh" "$backups"
    [ "$status" -eq 1 ]
    [[ "$output" == *'PostgreSQL backup validation failed. No archive was published.'* ]]
    [[ "$output" != *'PostgreSQL backup created:'* ]]
    [ "$(find "$backups" -mindepth 1 -print)" = "$good" ]
    [ "$(openssl dgst -sha256 < "$good")" = "$expected_digest" ]

    "$project_root/ops/restore.sh" "$good" cookies_restore_last_good
    [ "$(query cookies_restore_last_good 'SELECT count(*) FROM backup_probe')" = 512 ]
}

@test "an occupied archive name prevents publication and retention" {
    backups="$BATS_TEST_TMPDIR/backups"
    "$project_root/ops/backup.sh" "$backups"
    archives=("$backups"/cookiecraft-*.dump)
    [ "${#archives[@]}" -eq 1 ]
    good="${archives[0]}"
    touch -t 202001010100 "$good"
    expected_digest=$(openssl dgst -sha256 < "$good")

    # Place a directory at the exact name chosen for publication.
    mkdir "$BATS_TEST_TMPDIR/bin"
    cat > "$BATS_TEST_TMPDIR/bin/mktemp" <<'STUB'
#!/usr/bin/env bash
set -eu
pending=$("$REAL_MKTEMP" "$@")
occupied="${pending%/*}/${pending##*/.}.dump"
mkdir "$occupied"
printf 'existing contents\n' > "$occupied/keep"
printf '%s\n' "$pending"
STUB
    chmod 700 "$BATS_TEST_TMPDIR/bin/mktemp"

    run env "PATH=$BATS_TEST_TMPDIR/bin:$PATH" "REAL_MKTEMP=$(command -v mktemp)" \
        BACKUP_RETENTION_DAYS=2 "$project_root/ops/backup.sh" "$backups"
    [ "$status" -eq 1 ]
    [[ "$output" == *'PostgreSQL backup could not be published.'* ]]
    [[ "$output" != *'PostgreSQL backup created:'* ]]
    occupied=$(find "$backups" -maxdepth 1 -type d -name 'cookiecraft-*.dump' -print)
    [ -n "$occupied" ]
    [ "$(find "$occupied" -mindepth 1 -print)" = "$occupied/keep" ]
    [ "$(cat "$occupied/keep")" = 'existing contents' ]
    [ -z "$(find "$backups" -name '.cookiecraft-*' -print)" ]
    [ "$(openssl dgst -sha256 < "$good")" = "$expected_digest" ]
}

@test "a truncated archive restores no tables to the new database" {
    backups="$BATS_TEST_TMPDIR/backups"
    query cookies_backup_test 'CREATE TABLE backup_probe (id integer PRIMARY KEY)'
    query cookies_backup_test 'INSERT INTO backup_probe SELECT generate_series(1, 512)'
    "$project_root/ops/backup.sh" "$backups"
    archives=("$backups"/cookiecraft-*.dump)
    [ "${#archives[@]}" -eq 1 ]
    bytes=$(wc -c < "${archives[0]}")
    [ "$bytes" -gt 256 ]
    broken="$BATS_TEST_TMPDIR/truncated-restore.dump"
    head -c "$((bytes - 256))" "${archives[0]}" > "$broken"
    [ "$(query postgres "SELECT count(*) FROM pg_database WHERE datname = 'cookies_restore_broken'")" = 0 ]

    run "$project_root/ops/restore.sh" "$broken" cookies_restore_broken
    [ "$status" -eq 1 ]
    [[ "$output" == *'Restore failed after creating the new database.'* ]]
    [ "$(query cookies_restore_broken "SELECT count(*) FROM pg_tables WHERE schemaname = 'public'")" = 0 ]
    [ "$(query cookies_backup_test 'SELECT count(*) FROM backup_probe')" = 512 ]
}
