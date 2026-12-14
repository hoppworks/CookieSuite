#!/usr/bin/env bats

setup() {
    project_root="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    export COMPOSE_FILE="$project_root/compose.yaml"
    export COMPOSE_PROJECT_NAME="cookiecraft-backup-app-${BATS_ROOT_PID:-$$}-$RANDOM"
    export COMPOSE_DISABLE_ENV_FILE=1
    unset COMPOSE_ENV_FILES COMPOSE_PROFILES
    export COOKIECRAFT_IMAGE="${COOKIECRAFT_IMAGE:?Choose the application image already built for testing}"
    export POSTGRES_DB=cookies_source_app_test POSTGRES_USER=cookiecraft_test POSTGRES_PASSWORD=local-test-only
    export ADMIN_MAIL=admin@example.test MAIL_FROM_ADDRESS=cookies@example.test
    export APP_URL=http://127.0.0.1 APP_PORT=0 MAILPIT_PORT=0 TRUSTED_PROXIES=
    export APP_KEY
    APP_KEY="base64:$(openssl rand -base64 32)"
    target=cookies_restore_app_test
    restore_app=

    docker image inspect "$COOKIECRAFT_IMAGE" --format '{{.Id}}'
    docker compose up -d --wait db mailpit
    # Check the resolved Compose database before invoking a migration.
    [ "$(query "$POSTGRES_DB" 'SELECT current_database()')" = cookies_source_app_test ]
    docker compose run --rm --no-deps app php artisan migrate --force --no-interaction
    docker compose up -d --no-deps --wait app
}

teardown() {
    [[ "${COMPOSE_PROJECT_NAME:-}" == cookiecraft-backup-app-* ]] || return 1
    if [[ -n "$restore_app" ]]; then
        docker rm -f "$restore_app"
    fi
    docker compose down -v --remove-orphans
}

query() {
    docker compose exec -T db psql --no-psqlrc --set ON_ERROR_STOP=1 \
        --username "$POSTGRES_USER" --dbname "$1" --tuples-only --no-align --command "$2"
}

request() {
    curl --noproxy '*' --fail --silent --show-error --max-time 5 "$@"
}

create_cookie() {
    local url=$1 cookie_name=$2 jar form token status_code
    jar=$(mktemp "$BATS_TEST_TMPDIR/cookies.XXXXXXXX")
    form=$(request --cookie-jar "$jar" "$url/cookies/create")
    token=$(sed -n 's/.*name="_token" value="\([^"]*\)".*/\1/p' <<< "$form")
    [ -n "$token" ]
    status_code=$(request --cookie "$jar" --output /dev/null --write-out '%{http_code}' \
        --data-urlencode "_token=$token" --data-urlencode "name=$cookie_name" \
        --data 'quantity=42&production_date=2026-12-14' "$url/cookies")
    [ "$status_code" = 302 ]
}

@test "restored CookieSuite reads the saved cookie and excludes a later cookie" {
    source_address=$(docker compose port app 80)
    [[ "$source_address" =~ ^127\.0\.0\.1:[0-9]+$ ]]
    source_url="http://$source_address"
    cookie_in_dump='Restore probe inside backup'
    cookie_after_dump='Restore probe after backup'
    cookie_after_restore='Restore probe written on restored app'

    create_cookie "$source_url" "$cookie_in_dump"
    # Keep HTML, cookies and form tokens out of the Bats diagnostic output.
    source_before=$(request "$source_url/")
    [[ "$source_before" == *"$cookie_in_dump"* && "$source_before" != *"$cookie_after_dump"* ]]
    "$project_root/ops/backup.sh" "$BATS_TEST_TMPDIR/backups"
    archive=("$BATS_TEST_TMPDIR"/backups/cookiecraft-*.dump)

    create_cookie "$source_url" "$cookie_after_dump"
    source_after=$(request "$source_url/")
    [[ "$source_after" == *"$cookie_in_dump"* && "$source_after" == *"$cookie_after_dump"* ]]
    [ "$(query postgres "SELECT COUNT(*) FROM pg_database WHERE datname = '$target'")" = 0 ]
    "$project_root/ops/restore.sh" "${archive[0]}" "$target"

    # Launch the same image on the restored database without running migrations or sharing a session.
    restore_app=$(docker compose run -d --no-deps -p '127.0.0.1::80' -e "DB_DATABASE=$target" app)
    restore_address=$(docker port "$restore_app" 80/tcp)
    [[ "$restore_address" =~ ^127\.0\.0\.1:[0-9]+$ ]]
    # Docker has published the port while Apache can still be starting.
    request --retry 20 --retry-all-errors --retry-delay 1 --retry-max-time 30 \
        --output /dev/null "http://$restore_address/up"
    restore_url="http://$restore_address"
    restored=$(request "$restore_url/")
    [[ "$restored" == *"<td>$cookie_in_dump</td>"* && "$restored" != *"$cookie_after_dump"* ]]
    [[ "$restored" == *'<td>42</td>'* && "$restored" == *'<td>2026-12-14</td>'* ]]
    [[ "$restored" != *"$cookie_after_restore"* ]]

    create_cookie "$restore_url" "$cookie_after_restore"
    # Each GET without a cookie jar uses a fresh session.
    restored_after=$(request "$restore_url/")
    [[ "$restored_after" == *"<td>$cookie_in_dump</td>"* && "$restored_after" == *"<td>$cookie_after_restore</td>"* ]]
    [[ "$restored_after" != *"$cookie_after_dump"* ]]
    source_final=$(request "$source_url/")
    [[ "$source_final" == *"<td>$cookie_in_dump</td>"* && "$source_final" == *"<td>$cookie_after_dump</td>"* ]]
    [[ "$source_final" != *"$cookie_after_restore"* ]]
}
