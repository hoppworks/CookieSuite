#!/usr/bin/env bash
set -euo pipefail

mode=${1:-all}
case "$mode" in
    build|feature|browser|all) ;;
    *) printf 'Usage: %s [build|feature|browser|all]\n' "$0" >&2; exit 2 ;;
esac
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."

# Ignore operator configuration. Every invocation owns its Compose project and database data.
project="cookiecraft-tests-$(openssl rand -hex 8)"
compose=(docker compose --env-file /dev/null --project-name "$project" -f compose.yaml -f compose.test.yaml --profile '*')
APP_KEY="base64:$(openssl rand -base64 32)"
POSTGRES_PASSWORD="$(openssl rand -hex 24)"
export APP_KEY POSTGRES_PASSWORD
export APP_URL=http://127.0.0.1 APP_PORT=0 MAILPIT_PORT=0 SMTP_FAILURE_PORT=0
export TRUSTED_PROXIES='' ADMIN_MAIL=admin@example.test MAIL_FROM_ADDRESS=cookies@example.test
export POSTGRES_DB=cookiecraft_browser_test POSTGRES_USER=cookiecraft_test
export COOKIECRAFT_IMAGE="${COOKIECRAFT_IMAGE:-cookiecraft:verification}"
export COOKIECRAFT_TEST_IMAGE="${COOKIECRAFT_TEST_IMAGE:-cookiecraft:phpunit-verification}"

if [[ "$mode" == build ]]; then
    exec "${compose[@]}" build app phpunit
fi

cleanup() {
    local result=$?
    trap - EXIT
    if (( result != 0 )); then
        "${compose[@]}" ps --all
    fi
    if ! "${compose[@]}" down --volumes --remove-orphans; then
        result=1
    fi
    # Compose can return success when a resource it tried to remove is still in use.
    local label="label=com.docker.compose.project=$project"
    local containers volumes networks
    containers=$(docker ps -aq --filter "$label")
    volumes=$(docker volume ls -q --filter "$label")
    networks=$(docker network ls -q --filter "$label")
    if [[ -n "$containers$volumes$networks" ]]; then
        printf 'The isolated Compose run left resources behind.\n' >&2
        result=1
    fi
    exit "$result"
}
trap cleanup EXIT

assert_database() {
    local service=$1 expected=$2 actual
    # Read the environment of the isolated PostgreSQL service before handing control to Laravel.
    # shellcheck disable=SC2016
    actual=$("${compose[@]}" exec -T "$service" sh -ec \
        'psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -Atqc "SELECT current_database()"')
    if [[ "$actual" != "$expected" ]]; then
        printf 'Refusing to migrate an unexpected test database for %s.\n' "$service" >&2
        exit 1
    fi
}

migrate() {
    "${compose[@]}" run -T --rm --no-deps --pull never "$1" php artisan migrate --force --no-interaction
}

if [[ "$mode" == feature || "$mode" == all ]]; then
    "${compose[@]}" up -d --wait db-phpunit
    assert_database db-phpunit cookiecraft_phpunit_test
    migrate phpunit
    "${compose[@]}" run -T --rm --no-deps --pull never phpunit vendor/bin/phpunit \
        --do-not-record-test-run-history --fail-on-skipped --fail-on-incomplete --fail-on-warning --fail-on-risky \
        --fail-on-phpunit-deprecation
fi

if [[ "$mode" == browser || "$mode" == all ]]; then
    "${compose[@]}" up -d --wait db db-smtp-failure mailpit
    assert_database db cookiecraft_browser_test
    assert_database db-smtp-failure cookiecraft_smtp_failure_test
    migrate app
    migrate app-smtp-failure
    "${compose[@]}" up -d --no-deps --no-build --pull never --wait app app-smtp-failure
    PLAYWRIGHT_BASE_URL="http://$("${compose[@]}" port app 80)"
    PLAYWRIGHT_SMTP_FAILURE_URL="http://$("${compose[@]}" port app-smtp-failure 80)"
    PLAYWRIGHT_MAILPIT_URL="http://$("${compose[@]}" port mailpit 8025)"
    export PLAYWRIGHT_BASE_URL PLAYWRIGHT_SMTP_FAILURE_URL PLAYWRIGHT_MAILPIT_URL
    ./scripts/check-http.sh "$PLAYWRIGHT_BASE_URL"
    CI=1 npm run test:e2e
fi
